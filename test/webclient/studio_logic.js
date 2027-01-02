// The Studio's pages for triggers, the engine and content exchange in a real browser (Playwright, if it
// is installed), against a running Studio. Prints what it shows as JSON for
// test/integration/test_logic_studio.rb.
"use strict";
const path = require("path");
let pw = null;
for (const p of [process.env.YAMIMUD_PLAYWRIGHT, "playwright", "playwright-core", ...(process.env.NODE_PATH || "").split(path.delimiter).filter(Boolean).map((d) => path.join(d, "playwright"))].filter(Boolean)) { try { pw = require(p); break; } catch (e) { /* the next */ } }
if (process.argv[2] === "available") { process.stdout.write(pw ? "yes" : "no"); process.exit(0); }

const out = { errors: [] };
(async () => {
  const fs = require("fs"); const os = require("os"); const { launch, context } = require("./browsers.js"); const b = await launch(pw);
  const p = await (await context(b, { viewport: { width: 1440, height: 900 }, acceptDownloads: true })).newPage();
  p.on("pageerror", (e) => out.errors.push(String(e.stack)));
  p.on("response", (r) => { if (r.status() >= 400 && r.status() !== 401 && r.status() !== 404) out.errors.push(`${r.status()} ${r.url()}`); });
  const settle = async (ms = 250) => { await p.waitForLoadState("networkidle"); await p.waitForTimeout(ms); };
  const view = async (label) => { await p.click(`#view button:text-is("${label}")`); await settle(); };
  const text = () => p.$eval("#view", (e) => e.innerText); const D = '[role="dialog"] '; const said = () => p.$eval(`${D}.logic-said`, (e) => e.innerText);
  const shot = async (n) => { if (process.env.SHOTS) await p.screenshot({ path: path.join(process.env.SHOTS, `studio_${n}.png`) }); };
  await p.goto(process.argv[3]); await p.fill("#login-account", "Owner"); await p.fill("#login-password", "secret123"); await p.click("#login-submit"); await p.waitForSelector("#tree .area, #tree li");
  await p.evaluate(() => showTab("logic")); await settle(); out.triggers = await text(); await shot("triggers");
  // a trigger, put together by hand
  await p.click('#view button:text("+ New trigger")'); await settle(600); await p.fill(`${D}input[aria-label="id"]`, "guard"); await p.selectOption(`${D}select[aria-label="Where it belongs"]`, "sanctum"); await p.selectOption(`${D}select[aria-label="Event"]`, "before_move"); await settle(500);
  out.event_help = await p.$eval(`${D}.fields`, (e) => e.innerText); await p.fill(`${D}input[aria-label="Places"]`, "exit:sanctum:hall/east");
  await p.click(`${D}.cond button:text("+ part")`); await p.fill(`${D}.cond input[aria-label="flag"]`, "trusted"); await p.selectOption(`${D}.cond-group legend select`, "any"); await p.click(`${D}.cond button:text("+ part")`);
  await p.selectOption(`${D}.cond-part:nth-of-type(2) select[aria-label="What is asked"]`, "compare"); await p.fill(`${D}.cond input[aria-label="Value"]`, "stat.strength"); await p.fill(`${D}.cond input[aria-label="Compared with"]`, "20");
  await p.fill(`${D}.acts input[aria-label="tell"]`, "You may pass."); await p.check(`${D}input[aria-label="refuses it"]`); await p.fill(`${D}textarea[aria-label="failure"]`, "Stop."); await settle(700); out.checked = await said(); await shot("trigger_editor");
  await p.fill(`${D}.cond input[aria-label="Value"]`, "luck.total"); await settle(700); out.wrong = await said(); await p.fill(`${D}.cond input[aria-label="Value"]`, "stat.strength"); await settle(700);
  await p.click(`${D}button:text("Save to the draft")`); await settle(600); out.saved = await p.evaluate(async () => (await get("/api/record", { type: "trigger", id: "guard", where: "sanctum" })).data); await shot("triggers_draft");
  await view("Try a condition"); await p.click('#view button:text("Does it hold?")'); await settle(); out.tried = await text(); await shot("try");
  await view("Running timers"); out.timers = await text(); await view("Reference"); out.words = await text(); await view("What ran"); await shot("journal");
  await p.evaluate(() => showTab("engine")); await settle(); out.health = await text(); await shot("health"); await view("Memory"); out.memory = await text(); await shot("memory"); await view("Events"); out.events = await text(); await view("Connections"); await shot("connections");
  await view("Snapshots"); await p.click('#view button:text("Take a snapshot")'); await settle(); await p.click('#view button:text("Compare with now")'); await settle(); await view("Look for trouble"); await p.click('#view button:text-is("Look")'); await settle(600); out.diagnostics = await text();
  await p.evaluate(() => showTab("exchange")); await settle(); await p.check('#view label:has-text("(sanctum)") input'); await p.click('#view button.primary:text-is("Export")'); await settle(600); out.exported = await text(); await shot("export");
  const [dl] = await Promise.all([p.waitForEvent("download"), p.click('#view button:text("Save ")')]); const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "yamimud-dl")), "sanctum.json"); await dl.saveAs(file);
  await view("Import"); await p.setInputFiles('#view input[type="file"]', file); await p.fill('#view input[aria-label="Other names"]', "sanctum=temple"); await p.click('#view button:text("Look at it")'); await settle(900); out.planned = await text(); await shot("import");
  await p.click('#view button.primary:text-is("Import")'); await settle(); await p.click('[data-role="confirm"]'); await settle(900); await p.click('#view button:text("Take back")'); await settle(); await p.click('[data-role="confirm"]'); await settle(900); out.imports = await text();
  await view("What uses what"); await p.fill('#view input[aria-label="Kind"]', "room"); await p.fill('#view input[aria-label="Id"]', "sanctum:garden"); await p.click('#view button:text-is("Look")'); await settle(600); out.uses = await text();
  await view("Reload parts of a pack"); await p.selectOption('#view select[aria-label="Pack"]', "own"); await p.check('#view label:has-text("triggers –") input'); await p.click('#view button:text("What would change?")'); await settle(600); out.reload = await text(); await shot("reload");
  await b.close(); process.stdout.write(JSON.stringify(out));
})().catch((e) => { process.stderr.write(String(e.stack || e)); process.exit(1); });
