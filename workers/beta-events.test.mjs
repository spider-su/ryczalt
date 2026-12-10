import test from "node:test";
import assert from "node:assert/strict";
import worker from "./beta-events.mjs";
import { readFileSync } from "node:fs";
import { runInNewContext } from "node:vm";
const origin = "https://ryczalt.smart-box.workers.dev";
const values = [];
const env = {BETA_EVENTS: {writeDataPoint: value => values.push(value)}, ASSETS: {fetch: () => new Response("asset")}};
const post = (path, headers = {Origin: origin}, body) => worker.fetch(new Request(origin + path, {method: "POST", headers, body}), env);
test("records only allowlisted aggregate events", async () => {
  values.length = 0;
  assert.equal((await post("/beta-event/group")).status, 204);
  assert.equal((await post("/beta-event/play")).status, 204);
  assert.deepEqual(values, [
    {indexes: ["ryczalt"], blobs: ["group"], doubles: [1]},
    {indexes: ["ryczalt"], blobs: ["play"], doubles: [1]}
  ]);
});
test("rejects payloads, query strings, unknown events, cross-origin and GET", async () => {
  values.length = 0;
  assert.equal((await post("/beta-event/unknown")).status, 404);
  assert.equal((await post("/beta-event/group?secret=ignored")).status, 404);
  assert.equal((await post("/beta-event/group", {Origin: "https://example.org"})).status, 403);
  assert.equal((await post("/beta-event/group", {Origin: origin}, "ignored")).status, 403);
  assert.equal((await worker.fetch(new Request(origin+"/beta-event/group"), env)).status, 405);
  assert.equal(values.length, 0);
});
test("static fallback is preserved", async () => {
  assert.equal(await (await worker.fetch(new Request(origin+"/"), env)).text(), "asset");
});
test("analytics failure doesn't cause server retry or false success", async () => {
  const response = await worker.fetch(new Request(origin+"/beta-event/group", {method:"POST", headers:{Origin:origin}}), {BETA_EVENTS:{writeDataPoint(){throw Error("unavailable")}}});
  assert.equal(response.status, 503);
});

test("same-origin browser POST with opaque Origin is accepted only with fetch metadata", async () => {
  values.length = 0;
  assert.equal((await post("/beta-event/group", {Origin:"null","Sec-Fetch-Site":"same-origin"})).status,204);
  assert.equal((await post("/beta-event/group", {Origin:"null","Sec-Fetch-Site":"cross-site"})).status,403);
  assert.equal(values.length,1);
});
test("client tracks only trusted allowlisted clicks and ignores scenario URLs", () => {
  let handler;
  const calls = [];
  const location = {hash:"#beta"};
  runInNewContext(readFileSync(new URL("../site/beta-events.js",import.meta.url),"utf8"),{
    location, document:{addEventListener(type,fn){assert.equal(type,"click"); handler=fn;}},
    fetch(path,options){calls.push([path,options.method,options.credentials,options.referrerPolicy]);return Promise.resolve();}
  });
  const click=(kind,isTrusted=true)=>handler({isTrusted,target:{closest:()=>({dataset:{betaEvent:kind}})}});
  click("group");click("play");click("unknown");click("group",false);
  location.hash="#it-v1=demo";click("group");
  assert.deepEqual(calls,[["/beta-event/group","POST","omit","no-referrer"],["/beta-event/play","POST","omit","no-referrer"]]);
});
