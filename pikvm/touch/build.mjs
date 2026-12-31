import {build} from "esbuild";
import {copyFileSync} from "node:fs";
await build({entryPoints: ["src/app.jsx", "src/app.css"], outdir: "dist", bundle: true, minify: true, format: "esm", target: ["es2022", "safari16.4"], jsx: "automatic", define: {"process.env.NODE_ENV": '"production"'}});
copyFileSync("src/index.html", "dist/index.html");
