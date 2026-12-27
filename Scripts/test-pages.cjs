const esbuild = require("esbuild");
const { execFileSync } = require("node:child_process");
const path = require("node:path");
process.chdir(path.resolve(__dirname,".."));
require("./web.cjs");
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
const run = (command,args) => execFileSync(command,args,{stdio:"inherit"});
run("xcrun",["swiftc","-swift-version","5","Sources/InputSources.swift","Sources/FrameBuffer.swift","Sources/DeviceCode.swift",
  "Sources/GuideVision.swift","Sources/GuideRecognition.swift","Sources/Capture.swift","Tests/OfflinePages.swift",
  "-o","build/offline-pages","-parse-as-library"]);
run("build/offline-pages",[]);
console.log("PASS offline React page integration / " + (widgets ? "HeroUI" : "portable button"));
