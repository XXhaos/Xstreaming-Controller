const esbuild = require("esbuild");
const fs = require("node:fs");
const out = "build/web";
fs.mkdirSync(out, {recursive:true});
const icons = Object.fromEntries(["view", "menu", "xbox"].map(name => {
  const icon = fs.readFileSync("Resources/icons/"+name+".svg","utf8");
  const path = icon.match(/<path d="([^"]+)"/)?.[1];
  if (!path) throw new Error("Missing controller icon " + name);
  return [name,path];
}));
esbuild.buildSync({
  entryPoints: ["Web/index.tsx"], outfile: out+"/ui.js", bundle: true,
  minify: true, platform: "browser", target: "safari16", jsx: "automatic",
  legalComments: "none", define: { "__PAD_ICONS__": JSON.stringify(icons), "process.env.NODE_ENV": '"production"' }
});
const result = esbuild.buildSync({
  entryPoints: ["Web/stream.ts"], format: "iife", globalName: "StreamScope",
  bundle: true, minify: true, platform: "browser", target: "chrome138", write: false,
});
fs.writeFileSync(out+"/stream.js", "(()=>{"+result.outputFiles[0].text+";return StreamScope.openStream()})()");
const home = esbuild.buildSync({
  entryPoints: ["Web/home.ts"], format: "iife", globalName: "HomeScope",
  bundle: true, minify: true, platform: "browser", target: "chrome138", write: false,
});
fs.writeFileSync(out+"/home.js", "((allowConfigured,fromLibrary)=>{"+home.outputFiles[0].text+";return HomeScope.startConsole(allowConfigured,fromLibrary)})");
for (const dep of ["react", "react-dom", "scheduler"]) {
  fs.copyFileSync("node_modules/"+dep+"/LICENSE", out+"/LICENSE-"+dep+".txt");
}
