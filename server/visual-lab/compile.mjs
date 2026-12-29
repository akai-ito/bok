// Treat the answer as source text only. No resolver, plugins, disk writes or execution.
import { transform } from "esbuild";
import { readFileSync } from "node:fs";
try {
  const source = readFileSync(0, "utf8");
  const {code} = await transform(source, {
    loader: "jsx", jsxFactory: "h", jsxFragment: "Col", target: "safari18",
    legalComments: "none", charset: "utf8", logLevel: "silent"
  });
  process.stdout.write(code);
} catch {
  process.exitCode = 1;
}
