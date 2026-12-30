import SwiftUI
import WebKit

// Only the worker sees the generated JavaScript. It receives a state snapshot and
// a control event, never the session, server address, or a native message handler.
@MainActor @Observable final class AnswerProgram: NSObject, WKNavigationDelegate {
  private(set) var tree: Element?
  private(set) var values = "[]"
  private(set) var problem: String?
  private var page: WKWebView?
  private var code = ""
  var onEdit: ((String) -> Void)?
  private var nextCode: String?
  private var busy = false
  private var queue: [Interaction] = []
  private struct Interaction {
    let id: Int
    let value: Any
    let continuous: Bool
  }

  // Send only a few rendered results, never the whole tree. A reserved key
  // outside the hook alphabet keeps this out of persisted or executable state.
  func followUp(_ saved: String, script: String) -> String {
    guard let tree, code == script, values == saved, !busy, problem == nil else { return saved }
    var results: [String] = []
    func collect(_ node: Element) {
      guard results.count < 6 else { return }
      let text: String
      switch node.tag {
      case "Metric": text = [node.text, node.formattedAmount].joined(separator: " ")
      case "Value": text = node.text
      default:
        for child in node.children { collect(child) }
        return
      }
      if !text.isEmpty && text.utf8.count <= 160 { results.append(text) }
    }
    collect(tree)
    guard !results.isEmpty,
      var object = try? JSONSerialization.jsonObject(with: Data(saved.utf8)) as? [String: Any],
      object.count < 240
    else { return saved }
    object["$display"] = results
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
      data.count <= 15000
    else { return saved }
    return String(decoding: data, as: UTF8.self)
  }

  private var suspended = false

  func present(_ script: String, state: @autoclosure () -> String) {
    if code == script, nextCode == nil, tree != nil || page != nil { return }
    if page != nil {
      revise(script)
    } else {
      load(script, state: state())
    }
  }

  // Finish any pending tap before releasing the isolated runtime. Keep the
  // native tree and its state so scrolling back never shows a short placeholder.
  func setVisible(_ visible: Bool) {
    suspended = !visible
    releaseIfIdle()
  }

  private func releaseIfIdle() {
    guard suspended, !busy, queue.isEmpty, nextCode == nil, tree != nil, page?.isLoading == false
    else { return }
    page?.navigationDelegate = nil
    page = nil
  }

  func revise(_ script: String) {
    guard page != nil, problem == nil else {
      load(script, state: values)
      return
    }
    if script == code {
      nextCode = nil
      return
    }
    nextCode = script
    flush()
  }

  func load(_ script: String, state: String = "[]") {
    stop()
    tree = nil
    problem = nil
    values = state
    code = script
    startPage()
  }

  private func startPage() {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.preferences.javaScriptCanOpenWindowsAutomatically = false
    let view = WKWebView(frame: .zero, configuration: config)
    page = view
    view.navigationDelegate = self
    view.loadHTMLString(
      """
      <!doctype html><meta http-equiv="Content-Security-Policy"
        content="default-src 'none'; script-src 'unsafe-eval'; worker-src blob:; connect-src 'none'; base-uri 'none'; form-action 'none'">
      """, baseURL: nil)
  }

  func stop() {
    page?.navigationDelegate = nil
    page?.stopLoading()
    page = nil
    code = ""
    busy = false
    nextCode = nil
    queue.removeAll()
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    if webView === page {
      if queue.isEmpty { send(-1, false) } else { flush() }
    }
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    if webView === page { fail() }
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    if webView === page { fail() }
  }

  private func fail() {
    stop()
    problem = "This answer couldn’t run. Try generating it again."
  }

  func send(_ id: Int, _ value: Any, continuous: Bool = false) {
    if id >= 0 { suspended = false }  // An interaction confirms that the view is on screen.
    if continuous && queue.last?.id == id { queue.removeLast() }
    guard queue.count < 40 else { return }
    queue.append(Interaction(id: id, value: value, continuous: continuous))
    if page == nil, !code.isEmpty { startPage() } else { flush() }
  }

  private func flush() {
    guard let view = page, !view.isLoading, !busy else { return }
    if queue.isEmpty, let nextCode {
      code = nextCode
      self.nextCode = nil
      queue.append(Interaction(id: -1, value: false, continuous: false))
    }
    guard !queue.isEmpty else { return }
    busy = true
    let event = queue.removeFirst()
    view.callAsyncJavaScript(
      Self.run,
      arguments: [
        "source": code, "slot": event.id, "input": event.value,
        "prior": values, "runtime": Self.worker,
      ],
      in: nil, in: .page
    ) { [weak self, weak view] result in
      guard let self, let view, self.page === view else { return }
      guard case .success(let raw as String) = result, raw.utf8.count <= 120000,
        let reply = try? JSONDecoder().decode(Output.self, from: Data(raw.utf8)),
        reply.tree.valid(at: 0), reply.state.count < 15000
      else { return self.fail() }
      self.tree = reply.tree
      self.values = reply.state
      self.busy = false
      if event.id >= 0 { self.onEdit?(reply.state) }
      self.flush()
      self.releaseIfIdle()
    }
  }

  private struct Output: Decodable {
    let tree: Element
    let state: String
  }

  // Each worker is disposable. A runaway render cannot hang the app or poison the next answer.
  private static let run = #"""
    const url = URL.createObjectURL(new Blob([runtime], {type:"text/javascript"}));
    const w = new Worker(url);
    try {
      return await new Promise((resolve,reject) => {
        const timer=setTimeout(()=>reject("Timeout"),1500);
        w.onerror=()=>{clearTimeout(timer);reject("Worker error")};
        w.onmessage=e=>{clearTimeout(timer);resolve(e.data)};
        w.postMessage({source,slot,input,prior});
      });
    } finally { w.terminate(); URL.revokeObjectURL(url); }
    """#

  static let worker = #"""
    onmessage = ({data:{source, slot, input, prior}}) => {
      const names = "\#(BokComponents.names)".split(" ");
      const state = JSON.parse(prior);
      let hooks = 0, actions = [], count = 0;
      const useState = (initial, key) => {
        const i = hooks++;
        const named = !Array.isArray(state);
        const k = named ? (key ?? "slot"+i) : i;
        if(named && (typeof k!=="string" || !/^[a-zA-Z][a-zA-Z0-9_.-]{0,63}$/.test(k) || k==="constructor")) throw Error("State key");
        const value = Object.hasOwn(state,k) ? state[k] : typeof initial === "function" ? initial() : initial;
        if(!named) state[k] = value;
        return [value, next => {state[k] = typeof next === "function" ? next(value) : next}];
      };
      function h(tag, props, ...children) {
        if (typeof tag === "function") return tag({...props, children});
        if (!names.includes(tag) || ++count > 240) throw Error("Unknown or too large");
        const p = props || {}, parts = children.flat(5).filter(c=>c != null && typeof c!=="boolean");
        const handler = p.onChange || p.onClick;
        if (["Slider","Check","Choice","Input","Button","Toggle","Segment","Chips","Stepper","Notes","DateInput","TimeInput","Rating"].includes(tag) && typeof handler!=="function") throw Error("Disconnected");
        const node = {tag, id:count, text:parts.filter(c=>typeof c!=="object").join("") || String(p.label ?? ""),
          children:parts.filter(c=>typeof c==="object"), tone:p.tone, unit:p.unit};
        if (handler) node.action=actions.push(handler)-1;
        if (tag==="Metric" && typeof p.value==="string") node.readout=p.value;
        if (tag==="Check" || tag==="Toggle") node.checked=!!p.checked;
        if (["Choice","Input","Notes","Segment","Chips","DateInput","TimeInput"].includes(tag)) node.selection=String(p.value??"");
        if (["Choice","Segment","Chips"].includes(tag)) node.options=p.options.map(String);
        for(const key of ["symbol","columns","rx","ry","start","end","latitude","longitude","points","values"]) {
          if (p[key] != null) node[key] = p[key];
        }
        for(const key of ["labels","headers"]) if(p[key]) node[key]=p[key].map(String);
        if(p.rows) node.rows=p.rows.map(row=>row.map(String));
        for (const key of ["min","max","step","value","x","y","x1","x2","y1","y2","width","height","cx","cy","r"]) {
          if (Number.isFinite(p[key])) node[key]=p[key];
        }
        return node;
      }
      const answer = Function("h","useState",...names,'"use strict";\n'+source+'\nreturn Answer;')(h,useState,...names);
      let tree=answer();
      if (slot >= 0) {
        actions[slot](input);
        hooks=0; actions=[]; count=0;
        tree=answer();
      }
      const result=JSON.stringify({tree, state:JSON.stringify(state)});
      if(result.length>120000) throw Error("Too large");
      postMessage(result);
    };
    """#

  struct Element: Decodable, Identifiable {
    let tag, text: String
    let id: Int
    let children: [Element]
    let action: Int?
    let tone, unit, selection, readout: String?
    let options: [String]?
    let checked: Bool?
    let columns: Int?
    let symbol: String?
    let labels, headers: [String]?
    let rows: [[String]]?
    let points: [[Double]]?
    let values: [Double]?
    let rx, ry, start, end, latitude, longitude: Double?
    let min, max, step, value: Double?
    let x, y, x1, y1, x2, y2, width, height, cx, cy, r: Double?

    func valid(at depth: Int) -> Bool {
      guard depth < 16, children.count <= 240, text.count <= 8000,
        children.allSatisfy({ $0.valid(at: depth + 1) }),
        BokComponents.allowed.contains(tag), (1...6).contains(columns ?? 1),
        (rows ?? []).count <= 100, (rows ?? []).allSatisfy({ $0.count <= 16 }),
        (headers ?? []).count <= 16, (values ?? []).count <= 300,
        (values ?? []).allSatisfy({ abs($0) < 1e12 }),
        (points ?? []).count <= 300,
        (points ?? []).allSatisfy({ $0.count == 2 && $0.allSatisfy { abs($0) < 1e9 } }),
        [
          min, max, step, value, x, y, x1, x2, y1, y2, width, height, cx, cy, r, rx, ry, start, end,
          latitude, longitude,
        ]
        .compactMap({ $0 }).allSatisfy({ abs($0) < 1e9 })
      else { return false }
      switch tag {
      case "Slider", "Stepper":
        return (max ?? 1) >= (min ?? 0) && (step ?? 1) >= 0.000001 && value != nil
      case "Choice", "Segment", "Chips":
        return !(options ?? []).isEmpty && (options?.count ?? 0) <= 40
      case "Drawing": return (width ?? 300) >= 1 && (height ?? 160) >= 1
      case "LineChart", "BarChart", "Sparkline", "AreaChart", "Donut":
        return !(values ?? []).isEmpty
      case "Table", "Heatmap": return rows?.first?.isEmpty == false
      case "Scatter", "Polygon", "Polyline": return !(points ?? []).isEmpty
      case "MapPin": return abs(latitude ?? 91) <= 90 && abs(longitude ?? 181) <= 180
      case "Metric": return value != nil || (1...256).contains(readout?.count ?? 0)
      case "Ring", "Gauge", "Bar", "Rating", "Delta", "Fraction": return value != nil
      default: return true
      }
    }

    var color: Color {
      switch tone {
      case "gold": return Ink.Figure.gold
      case "rose": return Ink.Figure.rose
      case "blue": return Ink.Figure.blue
      case "accent": return Ink.accent
      case "warning": return Ink.warning
      case "muted": return Ink.secondary
      default: return tag == "Caption" ? Ink.secondary : Ink.primary
      }
    }
  }
}

struct AnswerElement: View {
  let node: AnswerProgram.Element
  let program: AnswerProgram

  var children: some View {
    ForEach(node.children) { child in AnswerElement(node: child, program: program) }
  }

  @State private var taps = 0
  @State private var feedback = Feedback.selection
  @State private var lastStep: Double?
  @State private var lastTick = ContinuousClock.now - .seconds(1)
  @State var expanded = false

  func apply(_ value: Any, continuous: Bool = false) {
    guard let id = node.action else { return }
    // Feedback belongs to the gesture, never to a replay, re-render or restore.
    switch node.tag {
    case "Check", "Toggle":
      feedback = value as? Bool == true ? Feedback.check : Feedback.release
      taps += 1
    case "Input", "Notes": break
    case "Slider":
      if let amount = value as? Double, amount != (lastStep ?? node.value) {
        lastStep = amount
        if lastTick.duration(to: .now) >= .milliseconds(65) {
          feedback = Feedback.selection
          taps += 1
          lastTick = .now
        }
      }
    default:
      feedback = node.tag == "Button" ? Feedback.layer : Feedback.selection
      taps += 1
    }
    program.send(id, value, continuous: continuous)
  }

  var textValue: Binding<String> {
    Binding(get: { node.selection ?? "" }, set: { apply($0, continuous: true) })
  }

  var body: some View {
    content.sensoryFeedback(trigger: taps) { _, _ in feedback }
      .sensoryFeedback(Feedback.layer, trigger: expanded)
  }

  @ViewBuilder private var content: some View {
    switch node.tag {
    case "Col":
      VStack(alignment: .leading, spacing: 16) { children }.frame(
        maxWidth: .infinity, alignment: .leading)
    case "Row": HStack(spacing: 10) { children }
    case "Card":
      VStack(alignment: .leading, spacing: 12) { children }
        .frame(maxWidth: .infinity, alignment: .leading).padding(16).background(
          Ink.surface, in: RoundedRectangle(cornerRadius: 18))
    case "Divider": Divider()
    case "Spacer": Spacer(minLength: 0)
    case "Button":
      Button(node.text) { apply(true) }.buttonStyle(.bordered).controlSize(.large)
    case "Check":
      Button {
        apply(!(node.checked ?? false))
      } label: {
        CheckRow(label: node.text, quantity: nil, selected: node.checked == true)
      }.buttonStyle(.plain).accessibilityValue(node.checked == true ? "Checked" : "Unchecked")
    case "Choice":
      Picker(node.text, selection: textValue) {
        ForEach(Array((node.options ?? []).enumerated()), id: \.offset) { _, option in
          Text(verbatim: option).tag(option)
        }
      }.pickerStyle(.menu)
    case "Input":
      TextField(node.text, text: textValue).textFieldStyle(.roundedBorder)
    case "Bar", "Slider":
      let value = node.value ?? 0
      let low = node.min ?? 0
      let high = node.max ?? 1
      VStack(spacing: 5) {
        HStack {
          Text(verbatim: node.text)
          Spacer()
          Text(display)
            .monospacedDigit()
        }.font(.subheadline)
        if node.tag == "Slider" {
          Slider(
            value: Binding(
              get: { min(high, max(low, value)) }, set: { apply($0, continuous: true) }),
            in: low...(high > low ? high : low + 1),
            step: min(node.step ?? 1, high > low ? high - low : 1)
          )
          .disabled(high == low).accessibilityLabel(node.text).tint(Ink.accent)
        } else {
          ProgressView(value: min(1, max(0, value / max(0.001, high)))).tint(node.color)
        }
      }
    case "Drawing":
      illustration
    case "Title", "Text", "Caption", "Value":
      Text(verbatim: node.text)
        .font(
          node.tag == "Value"
            ? .largeTitle.weight(.medium)
            : node.tag == "Title"
              ? .title2.weight(.semibold) : node.tag == "Caption" ? .footnote : .body
        )
        .foregroundStyle(node.color).monospacedDigit()
        .accessibilityAddTraits(node.tag == "Title" ? .isHeader : [])
    default: extended
    }
  }
}
