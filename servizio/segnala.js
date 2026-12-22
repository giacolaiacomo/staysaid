// Riceve le segnalazioni mandate da Vocely (Impostazioni > Aiuto > Invia) e le apre come issue in un repo privato.
// Non salva niente e non scrive nei log ne' il testo ne' l'indirizzo di chi manda.

const REPO = "giacolaiacomo/vocely-segnalazioni";
const MASSIMO = 40_000;

const riga = (v, n) => (typeof v === "string" ? v.replace(/\s+/g, " ").trim().slice(0, n) : "");

/** Dal corpo ricevuto alla issue, o null se non e' una segnalazione. */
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
    // Assegnata: cosi' GitHub avvisa il padrone del repo a ogni segnalazione.
    assignees: [REPO.split("/")[0]],
  };
}

const b64 = (byte) => btoa(String.fromCharCode(...new Uint8Array(byte))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

/** Il biglietto firmato con cui l'App GitHub si presenta. `chiave`: PEM PKCS#8. */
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

    // Pochi invii al minuto per indirizzo e in tutto: l'indirizzo serve solo a contare, non si salva.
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
