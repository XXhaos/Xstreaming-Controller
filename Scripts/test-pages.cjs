const { execFileSync } = require("node:child_process");
const path = require("node:path");
process.chdir(path.resolve(__dirname,".."));
require("./web.cjs");
require("./build-fixture.cjs");
const run = (command,args) => execFileSync(command,args,{stdio:"inherit"});
run("xcrun",["swiftc","-swift-version","5","Sources/InputSources.swift","Sources/FrameBuffer.swift","Sources/DeviceCode.swift",
  "Sources/GuideVision.swift","Sources/GuideRecognition.swift","Sources/Capture.swift","Tests/OfflinePages.swift",
  "-o","build/offline-pages","-parse-as-library"]);
run("build/offline-pages",[]);
console.log("PASS offline React page integration / " + (process.env.XSC_WIDGET_MODULES ? "HeroUI" : "portable button"));
