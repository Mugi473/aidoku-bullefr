import json,re,sys,time,urllib.request
g=open('online.txt').read(); l=open('local.txt').read()
raw=lambda s,n:re.search(n+r'\s*=\s*(?:systemHead \+ )?`(.*?)`',s,re.S).group(1)
head=raw(g,'const systemHead'); system=head+raw(g,'const system '); free=raw(g,'const freeStyle'); polish=raw(l,'const polish')
js='\n\nRéponds en JSON. Dans "a_scene", dis en 40 mots au plus qui parle à qui, sur quel ton, et si un « you » est général. Dans "bulles", chaque clé est l\'identifiant d\'une bulle sur trois chiffres (b000 pour l\'id 0, b001 pour l\'id 1...) et sa valeur est uniquement la traduction française de cette bulle.'
VITE='Style voulu : adaptation libre, français parlé et spontané comme dans une édition française publiée, jamais de mot à mot. '
S=json.load(open('scenes.json')); out=json.load(open('r.json')) if len(sys.argv)>2 and sys.argv[2]=='+' else {}
def chat(m,msgs,**k):
    b=json.dumps({"model":m,"stream":False,"keep_alive":"10m","messages":msgs,"options":{"num_ctx":8192,"num_predict":2048,"temperature":k.pop('t',.3),"seed":1},**k}).encode()
    r=json.load(urllib.request.urlopen(urllib.request.Request('http://127.0.0.1:11434/api/chat',b,{'Content-Type':'application/json'}),timeout=1500))
    return r['message']['content'],r.get('prompt_eval_count',0),r.get('eval_count',0)
def app(m,L,libre):
    n=[f'b{i:03d}' for i in range(len(L))]; st={"type":"string"}
    sch={"type":"object","additionalProperties":False,"required":["a_scene","bulles","notes"],"properties":{"a_scene":st,"bulles":{"type":"object","additionalProperties":False,"required":n,"properties":{k:st for k in n}},"notes":st}}
    u={"serie":"Essai","notes_pages_precedentes":"" if libre else VITE,"fin_page_precedente":[],"bulles":[{"id":i,"page":0,"en":t} for i,t in enumerate(L)]}
    sy=system+(free if libre else '')+js
    k={"format":sch,"think":False}
    c,p,e=chat(m,[{"role":"system","content":sy},{"role":"user","content":json.dumps(u,ensure_ascii=False)}],**k); a=json.loads(c)
    if libre:
        u["premier_jet"]=a["bulles"];u["scene"]=a["a_scene"]
        c,p2,e2=chat(m,[{"role":"system","content":polish+sy[len(head):]},{"role":"user","content":json.dumps(u,ensure_ascii=False)}],**k); a=json.loads(c);p+=p2;e+=e2
    return [a["bulles"][x] for x in n],p,e
T="You are a professional English (en) to French (fr) translator. Your goal is to accurately convey the meaning and nuances of the original English text while adhering to French grammar, vocabulary, and cultural sensitivities.\nProduce only the French translation, without any additional explanations or commentary. Please translate the following English text into French:\n\n\n"
low=lambda s:re.sub(r'(^|[.!?]\s+)([a-z])',lambda m:m[1]+m[2].upper(),re.sub(r"\bi\b","I",s.lower()))
def tg(m,L,page):
    L=[low(x) for x in L]
    if page:
        c,p,e=chat(m,[{"role":"user","content":T+"\n".join(f"{i+1}. {x}" for i,x in enumerate(L))}],t=0)
        d=dict(re.findall(r'^(\d+)[.)]\s*(.+)$',c,re.M)); return [d.get(str(i+1),'(oubliée)') for i in range(len(L))],p,e
    r=[];P=E=0
    for x in L: c,p,e=chat(m,[{"role":"user","content":T+x}],t=0);r.append(c.strip());P+=p;E+=e
    return r,P,E
m=sys.argv[1]
modes={'TG bulle':lambda L:tg(m,L,0),'TG page':lambda L:tg(m,L,1)} if 'translate' in m else {m+' rapide':lambda L:app(m,L,0),m+' soigne':lambda L:app(m,L,1)}
for n,f in modes.items():
    for s,L in S.items():
        t=time.time()
        try: r,p,e=f(L)
        except Exception as x: r,p,e=[repr(x)[:200]],0,0
        print('RES '+json.dumps({"mode":n,"scene":s,"r":r,"p":p,"e":e,"s":round(time.time()-t,1)},ensure_ascii=False),flush=True)
