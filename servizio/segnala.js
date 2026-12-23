// Receives the reports sent from Staysaid (Settings > Help > Send) and opens them as issues in a private repo.
// Stores nothing and logs neither the text nor the address of the sender.

const REPO = "giacolaiacomo/vocely-segnalazioni";
const MASSIMO = 40_000;

const riga = (v, n) => (typeof v === "string" ? v.replace(/\s+/g, " ").trim().slice(0, n) : "");

/** From the received body to the issue, or null if it isn't a report. */
export function issue(corpo) {
  if (!corpo || typeof corpo !== "object") return null;
  const parole = typeof corpo.parole === "string" ? corpo.parole.trim().slice(0, 20_000) : "";
  if (!parole || !["problema", "idea"].includes(corpo.tipo)) return null;
  const dati = (Array.isArray(corpo.dati) ? corpo.dati : []).slice(0, 12).map((d) => riga(d, 200)).filter(Boolean);
  const contatto = riga(corpo.contatto, 200);
  const prima = riga(parole.split("\n")[0], 400);
  const titolo = prima.length > 70 ? prima.slice(0, 69).trimEnd() + "…" : prima;
  const coda = [...(contatto ? [`Contatto: ${contatto}`] : []), ...dati].map((d) => `- ${d}`).join("\n");
  return {
    title: (corpo.tipo === "problema" ? "Problema: " : "Idea: ") + titolo,
    body: coda ? `${parole}\n\n---\n${coda}` : parole,
    labels: [corpo.tipo],
    // Assigned: so GitHub notifies the repo owner of every report.
    assignees: [REPO.split("/")[0]],
  };
}

const b64 = (byte) => btoa(String.fromCharCode(...new Uint8Array(byte))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

/** The signed ticket the GitHub App presents itself with. `chiave`: PKCS#8 PEM. */
export async function biglietto(app, chiave, adesso = Date.now()) {
  const testo = (o) => b64(new TextEncoder().encode(JSON.stringify(o)));
  const s = Math.floor(adesso / 1000);
  const dati = `${testo({ alg: "RS256", typ: "JWT" })}.${testo({ iat: s - 60, exp: s + 540, iss: String(app) })}`;
  const der = Uint8Array.from(atob(chiave.replace(/-----[^-]+-----|\s/g, "")), (c) => c.charCodeAt(0));
  const k = await crypto.subtle.importKey("pkcs8", der, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  return `${dati}.${b64(await crypto.subtle.sign("RSASSA-PKCS1-v1_5", k, new TextEncoder().encode(dati)))}`;
}

async function github(percorso, gettone, corpo) {
  const r = await fetch(`https://api.github.com${percorso}`, {
    method: "POST",
    headers: { authorization: `Bearer ${gettone}`, accept: "application/vnd.github+json", "user-agent": "vocely-segnalazioni" },
    body: JSON.stringify(corpo),
  });
  if (!r.ok) throw new Error(`github ${percorso.split("/")[1]} ${r.status}`);
  return r.json();
}

const risposta = (stato, corpo) => Response.json(corpo, { status: stato });

export default {
  async fetch(richiesta, env) {
    if (new URL(richiesta.url).pathname !== "/segnala") return risposta(404, { errore: "non trovato" });
    if (richiesta.method !== "POST") return risposta(405, { errore: "solo POST" });
    if (Number(richiesta.headers.get("content-length") ?? 0) > MASSIMO) return risposta(413, { errore: "troppo lunga" });

    // Few submissions per minute per address and overall: the address is only used for counting, not saved.
    const chi = richiesta.headers.get("cf-connecting-ip") ?? "?";
    for (const [limite, chiave] of [[env.PER_INDIRIZZO, chi], [env.IN_TUTTO, "tutti"]]) {
      if (!(await limite.limit({ key: chiave })).success) return risposta(429, { errore: "troppe" });
    }

    let nuova = null;
    try {
      const testo = await richiesta.text();
      if (testo.length <= MASSIMO) nuova = issue(JSON.parse(testo));
    } catch {}
    if (!nuova) return risposta(400, { errore: "non valida" });

    try {
      const { token } = await github(`/app/installations/${env.INSTALLAZIONE}/access_tokens`, await biglietto(env.APP, env.CHIAVE), {
        repositories: [REPO.split("/")[1]], permissions: { issues: "write" },
      });
      await github(`/repos/${REPO}/issues`, token, nuova);
    } catch (e) {
      console.error(String(e.message));
      return risposta(502, { errore: "non consegnata" });
    }
    return risposta(201, { ok: true });
  },
};
