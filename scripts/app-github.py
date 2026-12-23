"""Creates the GitHub App that opens reports in the private repo and writes APP, INSTALLAZIONE and CHIAVE to a JSON file.
Used by pubblica-servizio.command. The key is never printed."""
import base64, http.server, json, os, secrets, subprocess, sys, time, urllib.parse, urllib.request, webbrowser

uscita, padrone, repo = sys.argv[1], sys.argv[2], sys.argv[3]
PORTA = 47123
stato = secrets.token_urlsafe(16)
manifesto = {"name": "Vocely segnalazioni", "url": "https://github.com/giacolaiacomo/staysaid", "public": False,
             "redirect_url": f"http://localhost:{PORTA}/fatto", "hook_attributes": {"url": "https://github.com/giacolaiacomo/staysaid", "active": False},
             "default_permissions": {"issues": "write"}, "default_events": []}
codice = None

class Pagina(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        global codice
        u = urllib.parse.urlparse(self.path); q = urllib.parse.parse_qs(u.query)
        if u.path == "/fatto" and q.get("state") == [stato] and q.get("code"):
            codice = q["code"][0]; testo = "<h2>App creata.</h2><p>Torna alla finestra del Terminale.</p>"
        elif u.path == "/":
            m = json.dumps(manifesto).replace("&", "&amp;").replace('"', "&quot;")
            testo = f'<form id=f method=post action="https://github.com/settings/apps/new?state={stato}"><input type=hidden name=manifest value="{m}"></form><script>f.submit()</script>'
        else:
            self.send_error(404); return
        self.send_response(200); self.send_header("content-type", "text/html; charset=utf-8"); self.end_headers(); self.wfile.write(testo.encode())

def api(metodo, percorso, gettone=None):
    r = urllib.request.Request("https://api.github.com" + percorso, method=metodo, headers={"accept": "application/vnd.github+json", "user-agent": "vocely"})
    if gettone: r.add_header("authorization", "Bearer " + gettone)
    return json.load(urllib.request.urlopen(r, timeout=30))

server = http.server.HTTPServer(("127.0.0.1", PORTA), Pagina); server.timeout = 1
webbrowser.open(f"http://localhost:{PORTA}/")
print("  Nel browser premi il pulsante verde «Create GitHub App»…", flush=True)
limite = time.time() + 900
while codice is None and time.time() < limite: server.handle_request()
if codice is None: sys.exit("  Nessuna risposta da GitHub: riapri questo script per riprovare.")
app = api("POST", f"/app-manifests/{codice}/conversions")
if app["owner"]["login"].lower() != padrone:
    sys.exit(f"  L'App e' nata sull'account {app['owner']['login']} e non su {padrone}: cancellala da GitHub > Settings > Developer settings,\n  passa all'account {padrone} nel browser e riapri questo script.")
chiave = subprocess.run(["openssl", "pkcs8", "-topk8", "-nocrypt"], input=app["pem"].encode(), capture_output=True, check=True).stdout.decode()

def biglietto():
    b = lambda x: base64.urlsafe_b64encode(x).rstrip(b"=").decode()
    ora = int(time.time())
    d = b(b'{"alg":"RS256","typ":"JWT"}') + "." + b(json.dumps({"iat": ora - 60, "exp": ora + 540, "iss": str(app["id"])}).encode())
    nome = uscita + ".pem"
    with open(os.open(nome, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f: f.write(chiave)
    try: firma = subprocess.run(["openssl", "dgst", "-sha256", "-sign", nome], input=d.encode(), capture_output=True, check=True).stdout
    finally: os.remove(nome)
    return d + "." + b(firma)

print(f"  App creata. Ora la installi: scegli «Only select repositories», il repo «{repo}», poi «Install».", flush=True)
webbrowser.open(f"https://github.com/apps/{app['slug']}/installations/new")
limite = time.time() + 900
while time.time() < limite:
    time.sleep(3)
    try: installate = api("GET", "/app/installations", biglietto())
    except Exception: continue
    if installate:
        with open(os.open(uscita, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
            json.dump({"APP": str(app["id"]), "INSTALLAZIONE": str(installate[0]["id"]), "CHIAVE": chiave}, f)
        print("  Installata.", flush=True); sys.exit(0)
sys.exit("  Installazione non vista: riapri questo script per riprovare.")
