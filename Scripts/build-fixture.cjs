const esbuild = require("esbuild");
const path = require("node:path");
process.chdir(path.resolve(__dirname,".."));
// Optional local integration with the upstream UI package. The portable
// fixture needs only the existing React dependency and never launches Electron.
const widgets = process.env.XSC_WIDGET_MODULES;
const resolve = name => require.resolve(name, { paths: [widgets || process.cwd()] });
const aliases = widgets ? {
  "@heroui/button":resolve("@heroui/button"),
  "react":path.dirname(resolve("react/package.json")),
  "react-dom":path.dirname(resolve("react-dom/package.json")),
} : {};
esbuild.buildSync({ entryPoints:["Tests/BrowserFixture.tsx"], outfile:"build/offline-page.js",
  bundle:true, platform:"browser", target:"safari16", jsx:"automatic", alias:aliases,
  define: { "__REAL_BUTTON__":JSON.stringify(!!widgets), "process.env.NODE_ENV":'"production"' } });
