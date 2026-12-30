// Regenerate after changes to components.json. No generated answer runs during this build.
import {readFileSync, writeFileSync} from "node:fs"
const groups = JSON.parse(readFileSync(new URL("components.json",import.meta.url)))
const components = Object.values(groups).flat().map(line => line.split("(")[0])
if (new Set(components).size !== components.length) throw Error("Duplicate tag")
const code = [
  "// Generated from server/visual-lab/components.json by catalog.mjs.",
  "enum BokComponents {",
  "  static let names = " + JSON.stringify(components.join(" ")),
  '  static let allowed = Set(names.split(separator: " ").map(String.init))',
  "  static let groups = [",
  ...Object.entries(groups).map(([group,tags])=>'    ("'+group+'", '+JSON.stringify(tags)+'),'),
  "  ]", "}", ""
].join("\n")
writeFileSync(new URL("../../ios/Design/BokComponents.swift",import.meta.url),code)
