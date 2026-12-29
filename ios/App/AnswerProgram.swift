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
  private var busy = false
  private var queue: [Interaction] = []
  private struct Interaction {
    let id: Int
    let value: Any
    let continuous: Bool
  }

  func load(_ script: String) {
    stop()
    tree = nil
    problem = nil
    values = "[]"
    code = script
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
    queue.removeAll()
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    if webView === page { send(-1, false) }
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
    if continuous && queue.last?.id == id { queue.removeLast() }
    guard queue.count < 40 else { return }
    queue.append(Interaction(id: id, value: value, continuous: continuous))
    flush()
  }

  private func flush() {
    guard let view = page, !busy, !queue.isEmpty else { return }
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
      self.flush()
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
      const names = "Col Row Card Title Text Caption Value Divider Spacer Slider Check Choice Input Button Bar Drawing Rect Circle Line Label".split(" ");
      const state = JSON.parse(prior);
      let hooks = 0, actions = [], count = 0;
      const useState = initial => {
        const i = hooks++;
        if (i >= state.length) state[i] = typeof initial === "function" ? initial() : initial;
        return [state[i], next => {state[i] = typeof next === "function" ? next(state[i]) : next}];
      };
      function h(tag, props, ...children) {
        if (typeof tag === "function") return tag({...props, children});
        if (!names.includes(tag) || ++count > 240) throw Error("Unknown or too large");
        const p = props || {}, parts = children.flat(5).filter(c=>c != null && typeof c!=="boolean");
        const handler = p.onChange || p.onClick;
        if (["Slider","Check","Choice","Input","Button"].includes(tag) && typeof handler!=="function") throw Error("Disconnected");
        const node = {tag, id:count, text:parts.filter(c=>typeof c!=="object").join("") || String(p.label ?? ""),
          children:parts.filter(c=>typeof c==="object"), tone:p.tone, unit:p.unit};
        if (handler) node.action=actions.push(handler)-1;
        if (tag==="Check") node.checked=!!p.checked;
        if (tag==="Choice" || tag==="Input") node.selection=String(p.value??"");
        if (tag==="Choice") node.options=p.options.map(String);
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
    let tone, unit, selection: String?
    let options: [String]?
    let checked: Bool?
    let min, max, step, value: Double?
    let x, y, x1, y1, x2, y2, width, height, cx, cy, r: Double?

    func valid(at depth: Int) -> Bool {
      guard depth < 16, children.count <= 240, text.count <= 8000,
        children.allSatisfy({ $0.valid(at: depth + 1) }),
        [min, max, step, value, x, y, x1, x2, y1, y2, width, height, cx, cy, r]
          .compactMap({ $0 }).allSatisfy({ abs($0) < 1e9 })
      else { return false }
      switch tag {
      case "Slider": return (max ?? 1) >= (min ?? 0) && (step ?? 1) >= 0.000001 && value != nil
      case "Choice": return !(options ?? []).isEmpty && (options?.count ?? 0) <= 40
      case "Drawing": return (width ?? 300) >= 1 && (height ?? 160) >= 1
      case "Col", "Row", "Card", "Title", "Text", "Caption", "Value", "Divider", "Spacer",
        "Check", "Input", "Button", "Bar", "Rect", "Line", "Circle", "Label":
        return true
      default: return false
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

  private var children: some View {
    ForEach(node.children) { child in AnswerElement(node: child, program: program) }
  }

  private func apply(_ value: Any, continuous: Bool = false) {
    if let id = node.action { program.send(id, value, continuous: continuous) }
  }

  private var textValue: Binding<String> {
    Binding(get: { node.selection ?? "" }, set: { apply($0, continuous: true) })
  }

  @ViewBuilder var body: some View {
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
        HStack(spacing: 12) {
          Image(systemName: node.checked == true ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(node.checked == true ? Ink.accent : Ink.secondary)
          Text(verbatim: node.text).strikethrough(node.checked == true)
        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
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
          Text(value.formatted(.number.precision(.fractionLength(0...3))) + (node.unit ?? ""))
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
      Canvas { context, size in
        let scale = min(size.width / (node.width ?? 300), size.height / (node.height ?? 160))
        context.scaleBy(x: scale, y: scale)
        for mark in node.children {
          let paint = GraphicsContext.Shading.color(mark.color)
          switch mark.tag {
          case "Rect":
            context.fill(
              Path(
                CGRect(
                  x: mark.x ?? 0, y: mark.y ?? 0, width: mark.width ?? 0, height: mark.height ?? 0)),
              with: paint)
          case "Circle":
            let r = mark.r ?? 0
            context.fill(
              Path(
                ellipseIn: CGRect(
                  x: (mark.cx ?? 0) - r, y: (mark.cy ?? 0) - r, width: 2 * r, height: 2 * r)),
              with: paint)
          case "Line":
            var path = Path()
            path.move(to: CGPoint(x: mark.x1 ?? 0, y: mark.y1 ?? 0))
            path.addLine(to: CGPoint(x: mark.x2 ?? 0, y: mark.y2 ?? 0))
            context.stroke(path, with: paint, lineWidth: 2)
          case "Label":
            context.draw(
              Text(verbatim: mark.text).font(.caption).foregroundColor(mark.color),
              at: CGPoint(x: mark.x ?? 0, y: mark.y ?? 0))
          default: break
          }
        }
      }.aspectRatio(min(4, max(0.5, (node.width ?? 300) / (node.height ?? 160))), contentMode: .fit)
        .accessibilityElement().accessibilityLabel(node.text)
    default:
      Text(verbatim: node.text)
        .font(
          node.tag == "Value"
            ? .largeTitle.weight(.medium)
            : node.tag == "Title"
              ? .title2.weight(.semibold) : node.tag == "Caption" ? .footnote : .body
        )
        .foregroundStyle(node.color).monospacedDigit()
        .accessibilityAddTraits(node.tag == "Title" ? .isHeader : [])
    }
  }
}
