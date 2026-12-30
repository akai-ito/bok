import Foundation
import HealthKit
import ParallaxLogic

actor DeviceHealth {
  static let shared = DeviceHealth()
  private let store = HKHealthStore()
  private let sleep = HKCategoryType(.sleepAnalysis)
  private let mindful = HKCategoryType(.mindfulSession)
  private let workout = HKObjectType.workoutType()
  private let steps = HKQuantityType(.stepCount)
  private let distance = HKQuantityType(.distanceWalkingRunning)
  private let heart = HKQuantityType(.restingHeartRate)
  private let rate = HKQuantityType(.heartRate)
  private let cardio = HKQuantityType(.vo2Max)
  private var authorization: Task<Void, Error>?

  struct Reading: Sendable {
    var days: [HealthDay]
    var linked: Set<String> = []
    var failures: [String] = []
    var limited: Date?
  }

  func requestZones() async throws {
    try await store.requestAuthorization(toShare: [], read: [workout, rate])
  }

  private func authorize() async throws {
    guard HKHealthStore.isHealthDataAvailable() else {
      throw Failure("Apple Health is unavailable on this device.")
    }
    if authorization == nil {
      authorization = Task {
        try await store.requestAuthorization(
          toShare: [], read: [workout, sleep, steps, distance, heart, cardio, mindful])
      }
    }
    do { try await authorization?.value } catch {
      authorization = nil
      throw error
    }
    try Task.checkCancellation()
  }

  // Keep observations scoped to the visible Health tab. A new read always follows registration.
  func changes(zones: Bool) async throws -> AsyncThrowingStream<Void, Error> {
    try await authorize()
    var types: [HKSampleType] = [sleep, workout, mindful, heart, cardio, steps, distance]
    if zones { types.append(rate) }
    let descriptors = types.map { HKQueryDescriptor(sampleType: $0, predicate: nil) }
    let (stream, events) = AsyncThrowingStream<Void, Error>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    let query = HKObserverQuery(queryDescriptors: descriptors) { _, _, done, error in
      defer { done() }
      if let error { events.finish(throwing: error) } else { events.yield(()) }
    }
    events.onTermination = { [store] _ in store.stop(query) }
    store.execute(query)
    return stream
  }

  func read(_ window: HealthWindow, zones: Bool) async throws -> Reading {
    try await authorize()
    let cal = window.calendar
    let now = Date()
    let range = HKQuery.predicateForSamples(
      withStart: window.start, end: min(now, window.end), options: .strictStartDate)
    var result = Reading(days: window.days.filter { $0 <= now }.map(HealthDay.init))
    let indices = Dictionary(uniqueKeysWithValues: result.days.enumerated().map { ($1.id, $0) })
    async let sessions = meditationSessions(window)
    do {
      let workouts = try await HKSampleQueryDescriptor(
        predicates: [.workout(range)], sortDescriptors: [SortDescriptor(\.startDate)]
      ).result(for: store)
      for w in workouts {
        let title = activityName(w.workoutActivityType)
        let link = w.metadata?[HKMetadataKeySyncIdentifier] as? String
        var names: [String] = []
        for part in w.workoutActivities {
          let name = activityName(part.workoutConfiguration.activityType)
          if !names.contains(name) { names.append(name) }
        }
        var bands: [HeartZone] = []
        var bpm: Double?
        if #available(iOS 27.0, *), zones {
          bands =
            w.zoneGroup(for: rate)?.zoneDurations.map {
              HeartZone(index: $0.zone.index, seconds: $0.duration)
            } ?? []
          bpm = w.statistics(for: rate)?.averageQuantity()?.doubleValue(
            for: .count().unitDivided(by: .minute()))
        }
        guard let i = indices[cal.startOfDay(for: w.startDate)] else { continue }
        if let link {
          result.linked.insert(link.lowercased())
        }
        // Keep detail navigation stable if the set log arrives before its HealthKit workout.
        let localID = w.sourceRevision.source.bundleIdentifier == HKSource.default().bundleIdentifier
          ? link.flatMap(UUID.init(uuidString:)) : nil
        result.days[i].moves.append(
          .init(
            id: localID ?? w.uuid, name: title, start: w.startDate, seconds: w.duration,
            km: w.totalDistance?.doubleValue(for: .meterUnit(with: .kilo)), logID: link,
            zones: bands, averageBPM: bpm, activities: names.count > 1 ? names : [title]))
      }
    } catch {
      try Task.checkCancellation()
      result.failures.append("Workouts")
    }
    try Task.checkCancellation()
    do {
      if #available(iOS 27.0, *) {
        result.limited = try await store.earliestAuthorizedSampleDate(for: [sleep])[sleep]
      }
      // Include both edges of a night even when it crosses the displayed period.
      // The next morning tells us whether the final evening belongs to a later date.
      let sleepRange = HKQuery.predicateForSamples(
        withStart: cal.date(byAdding: .day, value: -1, to: window.start),
        end: min(cal.date(byAdding: .day, value: 1, to: window.end)!, now))
      let samples = try await HKSampleQueryDescriptor(
        predicates: [.categorySample(type: sleep, predicate: sleepRange)],
        sortDescriptors: [SortDescriptor(\.startDate)]
      ).result(for: store)
      var parts: [SleepPart] = []
      for sample in samples {
        let stage: SleepPart.Stage
        switch HKCategoryValueSleepAnalysis(rawValue: sample.value) {
        case .asleepCore: stage = .core
        case .asleepDeep: stage = .deep
        case .asleepREM: stage = .rem
        case .asleepUnspecified: stage = .unspecified
        case .awake: stage = .awake
        default: continue
        }
        parts.append(.init(stage, sample.startDate, sample.endDate))
      }
      result.days.resolveNights(
        SleepPart.nights(parts, calendar: cal), calendar: cal, now: now, earliest: result.limited)
    } catch {
      try Task.checkCancellation()
      result.failures.append("Sleep")
    }
    // HealthKit merges competing phone and watch sources for cumulative quantities.
    let daily: [(HKQuantityType, HKUnit, WritableKeyPath<HealthDay, Double?>)] = [
      (steps, .count(), \.steps), (distance, .meterUnit(with: .kilo), \.km),
      (heart, HKUnit.count().unitDivided(by: .minute()), \.pulse),
    ]
    for (type, unit, key) in daily {
      try Task.checkCancellation()
      do {
        let query = HKStatisticsCollectionQueryDescriptor(
          predicate: .quantitySample(type: type, predicate: range),
          options: type == heart ? .discreteAverage : .cumulativeSum, anchorDate: window.start,
          intervalComponents: DateComponents(day: 1))
        let values = try await query.result(for: store)
        for i in result.days.indices {
          let date = result.days[i].id
          guard let stat = values.statistics(for: date) else { continue }
          let value = type == heart ? stat.averageQuantity() : stat.sumQuantity()
          result.days[i][keyPath: key] = value?.doubleValue(for: unit)
        }
      } catch {
        try Task.checkCancellation()
        result.failures.append(
          type == steps ? "Steps" : type == distance ? "Distance" : "Resting heart rate")
      }
    }
    do {
      let measurements = try await HKSampleQueryDescriptor(
        predicates: [.quantitySample(type: cardio, predicate: range)],
        sortDescriptors: [SortDescriptor(\.startDate)]
      ).result(for: store)
      for sample in measurements {
        if let i = indices[cal.startOfDay(for: sample.startDate)] {
          result.days[i].cardio = sample.quantity.doubleValue(
            for: HKUnit.literUnit(with: .milli).unitDivided(by: HKUnit.gramUnit(with: .kilo))
              .unitDivided(by: .minute()))
        }
      }
    } catch {
      try Task.checkCancellation()
      result.failures.append("VO₂ max")
    }
    do {
      let byDate = try await sessions
      for (day, intervals) in byDate {
        if let i = indices[day] { result.days[i].setMeditations(intervals) }
      }
    } catch {
      try Task.checkCancellation()
      result.failures.append("Meditation")
    }
    return result
  }

  private func activityName(_ type: HKWorkoutActivityType) -> String {
    switch type {
    case .running: "Running"
    case .walking: "Walking"
    case .hiking: "Hiking"
    case .traditionalStrengthTraining, .functionalStrengthTraining: "Strength"
    case .yoga: "Yoga"
    case .swimming: "Swimming"
    case .cycling: "Cycling"
    case .rowing: "Rowing"
    case .highIntensityIntervalTraining: "Intervals"
    case .crossTraining: "Cross training"
    case .coreTraining: "Core"
    case .stairClimbing: "Stairs"
    case .mixedCardio: "Cardio"
    case .flexibility: "Flexibility"
    case .pilates: "Pilates"
    default: "Other workout"
    }
  }

  private func meditationSessions(_ window: HealthWindow) async throws -> [Date: [DateInterval]] {
    let range = HKQuery.predicateForSamples(
      withStart: window.start, end: min(window.end, .now), options: .strictStartDate)
    let samples = try await HKSampleQueryDescriptor(
      predicates: [.categorySample(type: mindful, predicate: range)],
      sortDescriptors: [SortDescriptor(\.startDate)]
    ).result(for: store)
    let intervals = samples.compactMap { sample -> DateInterval? in
      guard sample.endDate > sample.startDate else { return nil }
      return DateInterval(start: sample.startDate, end: sample.endDate)
    }
    return Dictionary(grouping: intervals) { window.calendar.startOfDay(for: $0.start) }
  }

  private func permit(_ type: HKSampleType) async throws {
    guard HKHealthStore.isHealthDataAvailable() else { throw Failure("Health is unavailable.") }
    try await store.requestAuthorization(toShare: [type], read: [type])
    guard store.authorizationStatus(for: type) == .sharingAuthorized else {
      throw Failure("Allow Bok to write this data in Health, then try again.")
    }
  }

  func addSleep(start: Date, end: Date) async throws {
    try await permit(sleep)
    let sample = HKCategorySample(
      type: sleep, value: HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue, start: start,
      end: end, metadata: [HKMetadataKeyWasUserEntered: true])
    try await store.save(sample)
  }

  func saveTraining(id: UUID, start: Date, end: Date, pauses: [DateInterval]) async throws {
    try await permit(workout)
    let key = id.uuidString.lowercased()
    let filter = HKQuery.predicateForObjects(
      withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: [key])
    let existing = try await HKSampleQueryDescriptor(
      predicates: [.workout(filter)], sortDescriptors: [], limit: 1
    ).result(for: store)
    guard existing.isEmpty else { return }
    let config = HKWorkoutConfiguration()
    config.activityType = .functionalStrengthTraining
    config.locationType = .indoor
    let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())
    try await builder.beginCollection(at: start)
    try await builder.addMetadata([HKMetadataKeySyncIdentifier: key, HKMetadataKeySyncVersion: 1])
    if !pauses.isEmpty {
      let events = pauses.flatMap { p in
        [
          HKWorkoutEvent(
            type: .pause, dateInterval: DateInterval(start: p.start, duration: 0), metadata: nil),
          HKWorkoutEvent(
            type: .resume, dateInterval: DateInterval(start: p.end, duration: 0), metadata: nil),
        ]
      }
      try await builder.addWorkoutEvents(events)
    }
    try await builder.endCollection(at: end)
    guard try await builder.finishWorkout() != nil else {
      throw Failure("Apple Health didn’t confirm this workout.")
    }
  }
}
