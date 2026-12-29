// From the Swift library's cross-platform spec fixture, at the same tag as ios/project.yml.
// Usage: node generate.mjs <path to openui checkout at 1.3.1>
import { readFileSync, writeFileSync } from "node:fs";
import { generateSystemPrompt } from "@openuidev/lang-core";

const root = process.argv[2] + "/packages/libraries/intelligent-ui-swift";
const spec = JSON.parse(readFileSync(root + "/Tests/OpenUIIntelligentUITests/Fixtures/expected-spec.json"));
const { schema, ...library } = spec;
const blocked = ["Image", "Link", "Markdown"];
for (const name of blocked) delete library.components[name];
for (const group of library.componentGroups) {
  group.components = group.components.filter(name => !blocked.includes(name));
}
const prompt = generateSystemPrompt({ library, promptOptions: {
  bindings: true,
  additionalRules: [
    "Use local $variables for every interactive control. Compute all dependent values from them.",
    "No tools, queries, forms, external links, remote content, or @ToAssistant. Use local actions only.",
    "Write only the program, starting with root = Col([...]). No fences or prose outside the program."
  ]
}});
writeFileSync(new URL("openui.txt", import.meta.url), prompt);
