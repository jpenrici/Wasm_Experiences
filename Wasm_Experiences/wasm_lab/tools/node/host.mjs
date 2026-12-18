// Runs an Emscripten MODULARIZE build and its JS driver under Node.
// Usage: node host.mjs <artifact.js> <driver.mjs>
import { createRequire } from "node:module";
import path from "node:path";
import { pathToFileURL } from "node:url";

const [artifactPath, driverPath] = process.argv.slice(2);
if (!artifactPath || !driverPath) {
  console.error("usage: host.mjs <artifact.js> <driver.mjs>");
  process.exit(2);
}

const require = createRequire(import.meta.url);
const createModule = require(path.resolve(artifactPath)); // the factory (EXPORT_NAME=createModule)
const driver = await import(pathToFileURL(path.resolve(driverPath)).href);

try {
  const module = await createModule({
    print: (text) => console.log(text),
    printErr: (text) => console.error(text),
  });
  await driver.run(module, (text) => console.log(text));
} catch (error) {
  console.error(error?.stack ?? String(error));
  process.exitCode = 1;
}
