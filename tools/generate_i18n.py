import html, json, os, re, subprocess, sys, urllib.parse, urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed
from html.parser import HTMLParser
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
URL = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("SHIELD_PANEL_URL")
if not URL:
    raise SystemExit("Indica o URL detetado do painel como argumento ou na variável SHIELD_PANEL_URL.")
EDGE = Path(r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe")

class VisibleText(HTMLParser):
    def __init__(self):
        super().__init__(); self.skip = 0; self.items = set()
    def handle_starttag(self, tag, attrs):
        if tag in {"script", "style", "noscript"}: self.skip += 1
        if not self.skip:
            for key, value in attrs:
                if key in {"title", "placeholder", "aria-label"} and value: self.add(value)
    def handle_endtag(self, tag):
        if tag in {"script", "style", "noscript"} and self.skip: self.skip -= 1
    def handle_data(self, data):
        if not self.skip: self.add(data)
    def add(self, value):
        value = re.sub(r"\s+", " ", html.unescape(value)).strip()
        for _ in range(2):
            if not any(mark in value for mark in ("Ã", "Â", "â€")): break
            try: value = value.encode("cp1252").decode("utf-8")
            except (UnicodeEncodeError, UnicodeDecodeError): break
        if len(value) > 1 and re.search(r"[A-Za-zÀ-ÿ]", value): self.items.add(value)

def mask(text):
    values = []
    patterns = [r"[A-Za-z]:\\[^\n]+?(?=(?:\s[·|]|$))", r"\b(?:DESKTOP|WIN|VPS|SERVER)-[A-Z0-9-]+\b", r"\b(?:\d{1,3}\.){3}\d{1,3}(?::\d+)?\b", r"\b\d+(?:[.,]\d+)?%?\b"]
    for pattern in patterns:
        def repl(match):
            token = f"__PH{len(values)}__"; values.append(match.group(0)); return token
        text = re.sub(pattern, repl, text, flags=re.I)
    return text, values

def translate(text, lang):
    query = urllib.parse.urlencode({"client":"gtx","sl":"pt","tl":lang,"dt":"t","q":text})
    request = urllib.request.Request("https://translate.googleapis.com/translate_a/single?" + query, headers={"User-Agent":"Mozilla/5.0"})
    with urllib.request.urlopen(request, timeout=20) as response:
        data = json.loads(response.read().decode("utf-8"))
    return "".join(part[0] for part in data[0] if part and part[0])

def brazilian(text):
    replacements = {
        "ficheiros":"arquivos", "ficheiro":"arquivo", "Guardar":"Salvar", "guardar":"salvar",
        "Utilizador":"Usuário", "utilizador":"usuário", "utilizadores":"usuários", "ecrã":"tela",
        "Detetar":"Detectar", "deteção":"detecção", "Ação":"Ação", "encerramento":"desligamento",
        "carrega em":"clique em", "Clica":"Clique", "clica":"clique", "palavra-passe":"senha",
        "telemóvel":"celular", "equipa":"equipe", "registo":"registro", "registos":"registros"
    }
    for a,b in replacements.items(): text = text.replace(a,b)
    return text

dom = subprocess.run([str(EDGE), "--headless=new", "--disable-gpu", "--no-first-run", "--virtual-time-budget=7000", "--dump-dom", URL], capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=30).stdout
parser = VisibleText(); parser.feed(dom)
runtime_messages = {
    "Desativar a proteção UDP? O painel continuará disponível após reiniciar.",
    "Ativar a proteção com os IPs e portas atualmente guardados?",
    "Não foi possível alterar a ativação:", "A aplicar e reiniciar…",
    "Reiniciar completamente o UDP Shield agora?", "A REINICIAR O SHIELD",
    "A encerrar o proxy UDP, painel e serviços. O novo processo arrancará automaticamente.",
    "O reinício está a demorar. Verifica o processo ou executa Ligar.bat.",
    "Falha ao solicitar reinício:", "Desligar completamente o UDP Shield?",
    "A proteção UDP e o painel ficarão offline até voltares a iniciar a aplicação. Confirmar?",
    "SHIELD DESLIGADO", "A encerrar o proxy UDP, painel web e todos os serviços da aplicação."
}
sources = sorted(parser.items | runtime_messages, key=lambda x: (len(x), x))
masked = {source: mask(source)[0] for source in sources}
jobs = {}
translations = {"en":{}, "fr":{}, "de":{}, "pt-BR":{}}
with ThreadPoolExecutor(max_workers=10) as pool:
    for source, normalized in masked.items():
        translations["pt-BR"][normalized] = brazilian(normalized)
        for lang in ("en", "fr", "de"):
            jobs[pool.submit(translate, normalized, lang)] = (lang, normalized)
    for future in as_completed(jobs):
        lang, normalized = jobs[future]
        try: translations[lang][normalized] = future.result()
        except Exception: translations[lang][normalized] = normalized

payload = json.dumps(translations, ensure_ascii=False, separators=(",", ":"))
engine = f'''(()=>{{
const packs={payload};
const names={{"pt-PT":"Português","pt-BR":"Português BR",en:"English",fr:"Français",de:"Deutsch"}};
let locale=localStorage.getItem("shieldLocale")||"pt-PT";const originals=new WeakMap(),originalAttrs=new WeakMap(),applied=new WeakMap();
function masked(value){{let vals=[];const pats=[/[A-Za-z]:\\\\[^\\n]+?(?=(?:\\s[·|]|$))/gi,/\\b(?:DESKTOP|WIN|VPS|SERVER)-[A-Z0-9-]+\\b/gi,/\\b(?:\\d{{1,3}}\\.){{3}}\\d{{1,3}}(?::\\d+)?\\b/g,/\\b\\d+(?:[.,]\\d+)?%?\\b/g];for(const p of pats)value=value.replace(p,m=>{{vals.push(m);return `__PH${{vals.length-1}}__`}});return [value,vals]}}
function restored(value,vals){{return value.replace(/__PH(\\d+)__/g,(_,i)=>vals[+i]??_)}}
function translated(value){{if(locale==="pt-PT")return value;const [key,vals]=masked(value.trim().replace(/\\s+/g," ")),hit=packs[locale]?.[key];if(!hit)return value;const lead=value.match(/^\\s*/)[0],tail=value.match(/\\s*$/)[0];return lead+restored(hit,vals)+tail}}
function textNode(n){{if(!originals.has(n))originals.set(n,n.nodeValue);const value=translated(originals.get(n));applied.set(n,value);if(n.nodeValue!==value)n.nodeValue=value}}
function node(root){{const walker=document.createTreeWalker(root,NodeFilter.SHOW_TEXT);let n;while(n=walker.nextNode()){{if(n.parentElement?.closest("script,style,code,pre,.no-translate"))continue;textNode(n)}}for(const el of root.querySelectorAll?.("[title],[placeholder],[aria-label]")||[])for(const attr of ["title","placeholder","aria-label"])if(el.hasAttribute(attr)){{const saved=originalAttrs.get(el)||{{}};if(!(attr in saved))saved[attr]=el.getAttribute(attr);originalAttrs.set(el,saved);el.setAttribute(attr,translated(saved[attr]))}}}}
function apply(){{document.documentElement.lang=locale;node(document.body);const select=document.querySelector("#languageSelect");if(select)select.value=locale}}
function mount(){{document.querySelector(".community-links")?.insertAdjacentHTML("afterbegin",`<label class="language-picker no-translate" title="Language"><i class="fa-solid fa-language"></i><select id="languageSelect">${{Object.entries(names).map(([v,n])=>`<option value="${{v}}">${{n}}</option>`).join("")}}</select></label>`);document.querySelector("#languageSelect").onchange=e=>{{locale=e.target.value;localStorage.setItem("shieldLocale",locale);location.reload()}};const nativeConfirm=window.confirm.bind(window),nativeAlert=window.alert.bind(window);window.confirm=value=>nativeConfirm(translated(String(value)));window.alert=value=>nativeAlert(translated(String(value)));apply();new MutationObserver(list=>{{for(const mutation of list){{if(mutation.type==="characterData"){{const n=mutation.target;if(applied.get(n)!==n.nodeValue){{originals.set(n,n.nodeValue);textNode(n)}}continue}}for(const added of mutation.addedNodes){{if(added.nodeType===1)node(added);else if(added.nodeType===3&&added.parentElement)node(added.parentElement)}}}}}}).observe(document.body,{{childList:true,characterData:true,subtree:true}})}}
window.ShieldI18n={{apply,t:translated,get locale(){{return locale}}}};document.readyState==="loading"?document.addEventListener("DOMContentLoaded",mount):mount();
}})();'''
output = Path(os.environ["LOCALAPPDATA"]) / "FiveMUdpShield-i18n.js"
output.write_text(engine, encoding="utf-8")
print(f"Generated {len(sources)} source strings and {sum(len(x) for x in translations.values())} translations")
print(output)
