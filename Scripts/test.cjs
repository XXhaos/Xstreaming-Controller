const { buildSync } = require("esbuild");
const { execFileSync } = require("node:child_process");
const { mkdirSync } = require("node:fs");
process.chdir(require("node:path").resolve(__dirname, ".."));
mkdirSync("build", { recursive: true });
const run = (command, args) => execFileSync(command, args, { stdio: "inherit" });
buildSync({
  entryPoints: ["Tests/gamepad.test.ts"], outfile: "build/gamepad.test.cjs",
  bundle: true, platform: "node", format: "cjs", packages: "external",
  target: "node20",
});
run(process.execPath, ["--test", "--test-reporter=spec", "build/gamepad.test.cjs"]);
if (process.platform === "darwin") {
  run("xcrun", ["swiftc", "-swift-version", "5", "Sources/Preferences.swift", "Sources/PrivatePipe.swift",
      "Sources/StreamLink.swift", "Sources/StreamActions.swift", "Sources/FrameBuffer.swift", "Tests/CoreTests.swift", "-o", "build/core-tests"]);
  run("build/core-tests", []);
  run("xcrun", ["swiftc", "-swift-version", "5", "Sources/InputSources.swift", "Sources/DeviceCode.swift", "Sources/Capture.swift",
      "Tests/CaptureTests.swift", "-o", "build/capture-tests"]);
  run("build/capture-tests", []);
  run("xcrun", ["swiftc", "-swift-version", "5", "Sources/InputSources.swift", "Sources/DeviceCode.swift",
      "Sources/Capture.swift", "Sources/FloorpLink.swift", "Sources/PrivatePipe.swift", "Sources/StreamActions.swift",
      "Sources/FrameBuffer.swift", "Sources/StreamLink.swift", "Sources/GuideVision.swift", "Sources/GuideRecognition.swift",
      "Sources/ConsoleProfiles.swift","Sources/ProfileVision.swift","Sources/ProfileNavigator.swift","Sources/TaskProgress.swift","Tests/FloorpLinkTests.swift", "-o","build/companion-tests"]);
  run("build/companion-tests", []);
  run("xcrun", ["swiftc", "-swift-version", "5", "Sources/PrivatePipe.swift",
      "Tests/PipeTests.swift", "-o", "build/pipe-tests"]);
  run("build/pipe-tests", []);
  run("xcrun", ["swiftc", "-swift-version", "5", "Sources/StreamActions.swift", "Sources/FrameBuffer.swift", "Sources/StreamLink.swift",
      "Tests/FlowTests.swift", "-o", "build/flow-tests"]);
  run("build/flow-tests", []);
  run("xcrun", ["swiftc", "-swift-version", "5", "Sources/PrivatePipe.swift", "Sources/StreamActions.swift",
      "Sources/FrameBuffer.swift", "Sources/StreamLink.swift", "Sources/GuideVision.swift", "Sources/GuideRecognition.swift",
      "Sources/AccountShortcut.swift", "Sources/DeviceCode.swift", "Tests/AccountTests.swift", "-o", "build/account-tests"]);
  run("build/account-tests", []);
  run("xcrun", ["swiftc", "-swift-version", "5", "Sources/PrivatePipe.swift", "Sources/StreamActions.swift",
      "Sources/FrameBuffer.swift", "Sources/StreamLink.swift", "Sources/GuideVision.swift", "Sources/QuitVision.swift",
      "Sources/GuideRecognition.swift", "Sources/DeviceCode.swift",
      "Sources/GameQuit.swift","Sources/ApexNavigator.swift","Sources/ApexVision.swift", "Tests/GameQuitTests.swift", "-o","build/game-quit-tests"]);
  run("build/game-quit-tests", []);
  run("xcrun", ["swiftc","-swift-version","5","Sources/PrivatePipe.swift","Sources/StreamActions.swift",
      "Sources/FrameBuffer.swift","Sources/StreamLink.swift","Sources/GuideVision.swift","Sources/GuideRecognition.swift",
      "Sources/DeviceCode.swift","Sources/ConsoleProfiles.swift","Sources/ProfileVision.swift","Sources/ProfileNavigator.swift","Sources/TaskProgress.swift",
      "Tests/ProfileTests.swift","-o","build/profile-tests"]);
  run("build/profile-tests", []);
} else console.log("Skipped AppKit-only checks. Run on macOS for full verification.");
