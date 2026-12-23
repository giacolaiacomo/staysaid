// node --test servizio/
import assert from "node:assert/strict";
import { createVerify, generateKeyPairSync } from "node:crypto";
import { test } from "node:test";
import servizio, { biglietto, issue } from "./segnala.js";

const { publicKey, privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
const chiave = privateKey.export({ type: "pkcs8", format: "pem" });
const si = { limit: async () => ({ success: true }) }, no = { limit: async () => ({ success: false }) };
const env = { APP: "12", INSTALLAZIONE: "34", CHIAVE: chiave, PER_INDIRIZZO: si, IN_TUTTO: si };
const manda = (corpo, e = env, metodo = "POST") =>
  servizio.fetch(new Request("https://x/segnala", { method: metodo, body: metodo === "POST" ? corpo : undefined }), e);

function conGithub(stati, prova) {
  return async () => {
    const vero = globalThis.fetch, viste = [];
    globalThis.fetch = async (url, o) => { viste.push([url, JSON.parse(o.body), o.headers]); return Response.json({ token: "t" }, { status: stati[viste.length - 1] ?? 201 }); };
    try { await prova(viste); } finally { globalThis.fetch = vero; }
  };
}

test("la issue porta parole, contatto e dati", () => {
  const i = issue({ tipo: "problema", parole: " Non incolla\nmai ", contatto: "a@b.it", dati: ["Staysaid: 1\n# x", 3] });
  assert.deepEqual(i, { title: "Problema: Non incolla", body: "Non incolla\nmai\n\n---\n- Contatto: a@b.it\n- Staysaid: 1 # x", labels: ["problema"], assignees: ["giacolaiacomo"] });
  for (const c of [null, 4, {}, { tipo: "problema", parole: "  " }, { tipo: "altro", parole: "x" }]) assert.equal(issue(c), null);
});

test("il biglietto e' firmato e scade entro dieci minuti", async () => {
  const [t, c, f] = (await biglietto(12, chiave, 1_000_000_000)).split(".");
  assert.ok(createVerify("RSA-SHA256").update(`${t}.${c}`).verify(publicKey, f, "base64url"));
  const d = JSON.parse(Buffer.from(c, "base64url"));
  assert.equal(d.iss, "12"); assert.ok(d.exp - d.iat <= 600);
});

test("una segnalazione buona apre una issue nel repo privato", conGithub([201, 201], async (viste) => {
  assert.equal((await manda(JSON.stringify({ tipo: "idea", parole: "x" }))).status, 201);
  assert.match(viste[0][0], /installations\/34\/access_tokens$/);
  assert.match(viste[1][0], /repos\/giacolaiacomo\/vocely-segnalazioni\/issues$/);
  assert.equal(viste[1][1].title, "Idea: x");
}));

test("se GitHub rifiuta lo si dice all'app", conGithub([201, 403], async () => {
  assert.equal((await manda(JSON.stringify({ tipo: "idea", parole: "x" }))).status, 502);
}));

test("rifiuta metodo, testo rotto, troppo lungo e troppi invii senza toccare GitHub", conGithub([], async (viste) => {
  assert.equal((await manda("", env, "GET")).status, 405);
  assert.equal((await manda("{")).status, 400);
  assert.equal((await manda(JSON.stringify({ tipo: "idea", parole: "x".repeat(50_000) }))).status, 400);
  assert.equal((await manda("{}", { ...env, PER_INDIRIZZO: no })).status, 429);
  assert.equal((await manda("{}", { ...env, IN_TUTTO: no })).status, 429);
  assert.equal(viste.length, 0);
}));
