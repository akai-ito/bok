// Only transform source. No bundling, resolving, plugins, disk writes or evaluation.
import { transform } from "esbuild"
import { readFileSync } from "node:fs"

const source = readFileSync(0, "utf8")
const preview = process.argv.includes("--preview")
const named = preview || process.argv.includes("--canvas")
const tags = new Set(Object.values(JSON.parse(readFileSync(new URL("components.json",import.meta.url))))
  .flat().map(s => s.split("(")[0]))

// Compile only complete top-level children. Esbuild checks every candidate,
// so partial attributes, handlers and nested elements never become a program.
function* candidates() {
  if (!preview) { yield source; return }
  const opening = /\breturn\s*(\(?\s*)<Col\s*>/.exec(source)
  if (!opening) return
  const suffix = "</Col>" + (opening[1].includes("(") ? ")" : "") + ";}"
  const body = source.slice(opening.index + opening[0].length)
  const ends = [...body.matchAll(/(?:\/>|<\/\w+>|\}\s*(?=\n|$))/g)]
  for (const end of ends.slice(-12).reverse()) {
    yield source.slice(0,opening.index+opening[0].length+end.index+end[0].length)+suffix
  }
}
async function compile(input) {
  const {code} = await transform(input, {
    loader: "jsx", jsxFactory: "h", jsxFragment: "Col", target: "safari18",
    legalComments: "none", charset: "utf8", logLevel: "silent"
  })
  if (!named) return code
  if (!/^(?:["']use strict["'];\s*)?function Answer\(\)/.test(code) || !code.includes("h(Col,")) throw Error("Root")
  for (const m of code.matchAll(/\bh\((\w+),/g)) if (!tags.has(m[1])) throw Error("Unknown tag")
  // Make ordinary React-style declarations stable when a later revision inserts
  // a hook. Explicit keys in the two-argument form take priority.
  return code.replace(/(\b(?:const|let|var) \[([A-Za-z]\w*), \w+\] = )useState\(/g,
    (_,prefix,name)=>prefix+'((initial,key)=>useState(initial,key??"'+name+'"))(')
}
let result
for (const candidate of candidates()) {
  try { result=await compile(candidate); break } catch { /* Try an earlier complete child. */ }
}
if (result) process.stdout.write(result)
else if (!preview) process.exitCode = 1
