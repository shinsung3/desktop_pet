#!/usr/bin/env python3
"""데브몬 대시보드 — 로컬 개발 PC용 프로세스 감시 + kill 웹 화면 (macOS, 외부 의존성 없음)
데브몬 펫(DevMon.app) 우클릭 → "대시보드 보기" 로 열림. 단독 실행도 가능.

CPU 절약: 브라우저가 화면을 보고 있을 때만 수집하고(10초 동안 요청 없으면 쉼),
--idle-exit 를 주면 2분 동안 요청이 없을 때 스스로 종료.

- CPU/메모리 갑자기 많이 먹는 프로세스 표시 (PID 포함) + macOS 알림
- LISTEN 중인 포트 목록 (8080 등) + 중복 실행된 Java 서버 감지
- 버튼으로 kill -9 (강제 종료)

실행:  python3 devmon.py            # http://127.0.0.1:9999 자동으로 열림
옵션:  --port 9999 --cpu 150 --mem-gb 4 --no-open --no-notify
"""
import argparse
import json
import os
import re
import secrets
import signal
import subprocess
import threading
import time
import webbrowser
from collections import defaultdict, deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TOKEN = secrets.token_hex(16)
MY_PID = os.getpid()
MY_UID = os.getuid()
DEV_PORTS = {3000, 3001, 4200, 5173, 8000, 8080, 8081, 8443, 9000, 9090}

state_lock = threading.Lock()
state = {"procs": [], "ports": [], "dupes": [], "orphans": [], "ts": 0}
history = defaultdict(lambda: deque(maxlen=10))  # pid -> recent cpu samples
alerted = {}  # pid -> last alert time
last_request = time.time()
IDLE_PAUSE, IDLE_EXIT = 10, 120


def sh(cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=10).stdout
    except Exception:
        return ""


FQCN = re.compile(r"^[A-Za-z_][\w$]*(\.[A-Za-z_][\w$]*)+$")
JAR = re.compile(r"(?:^|\s)-jar\s+(\S+\.jar)")


def java_label(args):
    """java 커맨드라인에서 jar 이름 또는 main class 추출.
    경로/클래스패스에 공백이 있을 수 있어서(IntelliJ IDEA.app 등) 토큰 위치 대신 패턴으로 찾는다."""
    if not re.search(r"/java(\s|$)|^java(\s|$)", args):
        return None
    m = JAR.search(args)
    if m:
        return os.path.basename(m.group(1))
    for t in args.split()[1:]:
        if FQCN.match(t) and not t.endswith((".jar", ".app")):
            return t
    return "java"


# ---------- 중복 / 고아 판정 (devmon.py 와 devmon.3s.py 에 같은 코드) ----------
EPHEMERAL_MIN = 49152  # macOS 임시 포트 시작. 이 이상은 내부 통신용이라 서버 포트로 안 봄
# 원래 여러 개 뜨는 데몬 — 중복으로 안 봄
DAEMONS = {"GradleDaemon", "KotlinCompileDaemon", "GradleWrapperMain", "GradleMain",
           "RemoteMavenServer36", "RemoteMavenServer", "GradleWorkerMain"}
# 부모(IDE 빌드 프로세스)가 죽으면 남는 빌드 찌꺼기 — PPID 1 이면 고아
BUILD_LEFTOVERS = {"ExternalJavacProcess", "GradleWorkerMain",
                   "org.jetbrains.jps.cmdline.Launcher", "org.jetbrains.jps.cmdline.BuildMain"}


def short_name(label):
    return label.rsplit(".", 1)[-1] if label else label


def server_ports(ports):
    return sorted(p for p in ports if p < EPHEMERAL_MIN)


def classify(procs, ports_by_pid):
    """procs: pid/ppid/java/mine/... dict 목록. ports_by_pid: pid -> [port].
    반환 (dupes, orphans): 각각 [{"label", "reason", "procs": [...]}]"""
    def row(p):
        return {"pid": p["pid"], "etime": p["etime"], "cpu": p["cpu"], "mem_mb": p["mem_mb"],
                "ports": server_ports(ports_by_pid.get(p["pid"], []))}

    orphan_g, app_g = {}, {}
    for p in procs:
        jl = p.get("java")
        if not p["mine"] or not jl or jl == "java":
            continue
        sn = short_name(jl)
        if (jl in BUILD_LEFTOVERS or sn in BUILD_LEFTOVERS) and p["ppid"] == 1:
            orphan_g.setdefault(jl, []).append(row(p))
        elif sn not in DAEMONS and jl not in BUILD_LEFTOVERS and sn not in BUILD_LEFTOVERS:
            app_g.setdefault(jl, []).append(row(p))

    dupes = []
    for label, rows in app_g.items():
        if len(rows) < 2:
            continue
        with_port = [r for r in rows if r["ports"]]
        no_port = [r for r in rows if not r["ports"]]
        all_ports = [x for r in with_port for x in r["ports"]]
        if no_port and with_port:
            reason = f"포트 없이 떠 있는 인스턴스 {len(no_port)}개 (기동 실패/좀비 의심)"
        elif no_port:
            reason = f"같은 앱 {len(rows)}개, 서버 포트 없음"
        elif len(all_ports) != len(set(all_ports)):
            reason = "같은 포트를 여러 프로세스가 열고 있음"
        else:
            continue  # 전부 다른 포트로 서비스 중 → 일부러 띄운 것으로 보고 제외
        rows.sort(key=lambda r: (not r["ports"], r["pid"]))
        dupes.append({"label": label, "reason": reason, "procs": rows})

    orphans = [{"label": k, "reason": "부모(IDE 빌드 프로세스)가 종료돼 남은 고아 (PPID 1)",
                "procs": sorted(v, key=lambda r: r["pid"])}
               for k, v in sorted(orphan_g.items(), key=lambda kv: -len(kv[1]))]
    return dupes, orphans


def collect_procs():
    out = sh(["ps", "-Ao", "pid=,ppid=,uid=,pcpu=,rss=,etime=,args="])
    procs = []
    for line in out.splitlines():
        parts = line.split(None, 6)
        if len(parts) < 7:
            continue
        pid, ppid, uid, cpu, rss, etime, args = parts
        try:
            p = {
                "pid": int(pid), "ppid": int(ppid), "uid": int(uid),
                "cpu": float(cpu), "mem_mb": int(rss) / 1024,
                "etime": etime, "args": args,
            }
        except ValueError:
            continue
        p["name"] = os.path.basename(args.split()[0]) if args else "?"
        p["java"] = java_label(args)
        p["mine"] = p["uid"] == MY_UID
        procs.append(p)
    return procs


def collect_ports():
    out = sh(["lsof", "-nP", "-iTCP", "-sTCP:LISTEN"])
    seen = {}
    for line in out.splitlines()[1:]:
        cols = line.split()
        if len(cols) < 9:
            continue
        name = cols[8]
        try:
            port = int(name.rsplit(":", 1)[1])
            pid = int(cols[1])
        except (IndexError, ValueError):
            continue
        seen[(port, pid)] = {"port": port, "pid": pid, "cmd": cols[0], "addr": name}
    return sorted(seen.values(), key=lambda x: (x["port"], x["pid"]))


def notify(title, msg):
    msg = msg.replace('"', "'")
    title = title.replace('"', "'")
    sh(["osascript", "-e", f'display notification "{msg}" with title "{title}" sound name "Funk"'])


def sampler(interval, cpu_alert, mem_alert_mb, do_notify, idle_exit=False):
    while True:
        idle = time.time() - last_request
        if idle_exit and idle > IDLE_EXIT:
            os._exit(0)
        if idle > IDLE_PAUSE:      # 아무도 안 보고 있으면 수집 안 함
            time.sleep(1)
            continue
        procs = collect_procs()
        ports = collect_ports()
        alive = set()
        for p in procs:
            alive.add(p["pid"])
            h = history[p["pid"]]
            h.append(p["cpu"])
            p["spark"] = list(h)
            hot_cpu = len(h) >= 3 and all(c >= cpu_alert for c in list(h)[-3:])
            hot_mem = p["mem_mb"] >= mem_alert_mb
            p["hot"] = hot_cpu or hot_mem
            if p["hot"] and do_notify and p["pid"] != MY_PID:
                last = alerted.get(p["pid"], 0)
                if time.time() - last > 300:
                    alerted[p["pid"]] = time.time()
                    why = f"CPU {p['cpu']:.0f}%" if hot_cpu else f"MEM {p['mem_mb'] / 1024:.1f}GB"
                    notify("devmon ⚠️", f"{p['java'] or p['name']} (PID {p['pid']}) {why}")
        for pid in list(history):
            if pid not in alive:
                history.pop(pid, None)
                alerted.pop(pid, None)

        # 포트별 PID / 중복 java 서버
        port_pids = defaultdict(set)
        for e in ports:
            port_pids[e["port"]].add(e["pid"])
        listen_pids = defaultdict(list)
        for e in ports:
            listen_pids[e["pid"]].append(e["port"])
        by_pid = {p["pid"]: p for p in procs}
        for e in ports:
            e["dup_port"] = len(port_pids[e["port"]]) > 1
            e["dev"] = e["port"] in DEV_PORTS
            pr = by_pid.get(e["pid"])
            e["label"] = (pr and (pr["java"] or pr["name"])) or e["cmd"]
            e["etime"] = pr["etime"] if pr else ""
            e["mine"] = pr["mine"] if pr else False

        dupes, orphans = classify(procs, listen_pids)
        for e in ports:
            e["ephemeral"] = e["port"] >= EPHEMERAL_MIN

        with state_lock:
            state.update(procs=procs, ports=ports, dupes=dupes, orphans=orphans, ts=time.time())
        time.sleep(interval)


def do_kill(pid, force):
    if pid in (0, 1, MY_PID):
        return False, "이 PID는 kill 할 수 없음"
    try:
        os.kill(pid, signal.SIGKILL if force else signal.SIGTERM)
        return True, f"{'kill -9' if force else 'kill'} {pid} 보냄"
    except ProcessLookupError:
        return False, "이미 없는 프로세스"
    except PermissionError:
        return False, "권한 없음 (다른 사용자/시스템 프로세스)"


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _send(self, code, body, ctype="application/json"):
        data = body.encode() if isinstance(body, str) else body
        self.send_response(code)
        self.send_header("Content-Type", ctype + "; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/":
            return self._send(200, PAGE.replace("__TOKEN__", TOKEN), "text/html")
        if self.path == "/api/state":
            if self.headers.get("X-Token") != TOKEN:
                return self._send(403, '{"error":"token"}')
            global last_request
            last_request = time.time()
            with state_lock:
                return self._send(200, json.dumps(state))
        self._send(404, "{}")

    def do_POST(self):
        if self.path != "/api/kill" or self.headers.get("X-Token") != TOKEN:
            return self._send(403, '{"error":"forbidden"}')
        n = int(self.headers.get("Content-Length", 0))
        try:
            body = json.loads(self.rfile.read(n) or b"{}")
            ok, msg = do_kill(int(body["pid"]), bool(body.get("force")))
        except Exception as e:
            ok, msg = False, str(e)
        self._send(200, json.dumps({"ok": ok, "msg": msg}))


PAGE = r"""<!DOCTYPE html><html lang="ko"><head><meta charset="utf-8">
<title>데브몬 대시보드</title><style>
:root{--bg:#0f1115;--card:#171a21;--line:#262a33;--fg:#e6e8ee;--dim:#8a90a0;--hot:#ff5c5c;--warn:#ffb020;--ok:#3ecf8e;--acc:#6aa8ff}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--fg);font:13px/1.45 -apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif}
header{display:flex;align-items:center;gap:16px;padding:14px 20px;border-bottom:1px solid var(--line);position:sticky;top:0;background:var(--bg);z-index:2}
h1{font-size:16px;margin:0}h1 b{color:var(--acc)}.dim{color:var(--dim)}
main{display:grid;grid-template-columns:1fr 1fr;gap:16px;padding:16px 20px}
section{background:var(--card);border:1px solid var(--line);border-radius:10px;overflow:hidden}
section.full{grid-column:1/-1}h2{font-size:13px;margin:0;padding:10px 14px;border-bottom:1px solid var(--line);display:flex;justify-content:space-between}
table{width:100%;border-collapse:collapse}th,td{padding:6px 10px;text-align:left;border-bottom:1px solid var(--line);white-space:nowrap}
th{color:var(--dim);font-weight:500;font-size:12px}td.num{text-align:right;font-variant-numeric:tabular-nums}
td.cmd{max-width:420px;overflow:hidden;text-overflow:ellipsis}tr.hot td{background:rgba(255,92,92,.10)}tr.hot td:first-child{box-shadow:inset 3px 0 var(--hot)}
.tag{display:inline-block;padding:1px 6px;border-radius:4px;font-size:11px;margin-left:4px}.t-hot{background:var(--hot);color:#000}.t-dev{background:#24314a;color:var(--acc)}.t-dup{background:var(--warn);color:#000}
button{background:#2a2f3a;color:var(--fg);border:1px solid #3a4150;border-radius:5px;padding:2px 8px;font-size:12px;cursor:pointer}
button:hover{border-color:var(--acc)}button.k9{background:#3a1d1d;border-color:#6a2c2c}button.k9:hover{border-color:var(--hot)}
button:disabled{opacity:.35;cursor:not-allowed}.bar{height:6px;background:#262a33;border-radius:3px;width:70px;display:inline-block;vertical-align:middle;margin-left:6px;overflow:hidden}.bar i{display:block;height:100%}
.empty{padding:14px;color:var(--dim)}#toast{position:fixed;bottom:18px;right:18px;background:#222837;border:1px solid var(--line);padding:10px 14px;border-radius:8px;opacity:0;transition:.2s}
#toast.on{opacity:1}input{background:#0f1115;border:1px solid var(--line);color:var(--fg);border-radius:5px;padding:4px 8px;width:200px}
svg{vertical-align:middle}
</style></head><body>
<header><h1>데브몬 <b>대시보드</b></h1><span class="dim" id="ts">-</span>
<span style="flex:1"></span><input id="q" placeholder="필터 (이름/PID/포트)"><label class="dim"><input type="checkbox" id="mine" checked style="width:auto"> 내 프로세스만</label></header>
<main>
<section class="full" id="dupesWrap" style="display:none"><h2><span>⚠️ 중복 실행 의심 서버</span><span class="dim">같은 앱인데 포트 없이 떠 있거나 같은 포트 · 다른 포트로 각각 서비스 중이면 제외</span></h2><table id="dupes"></table></section>
<section class="full" id="orphansWrap" style="display:none"><h2><span>🧹 고아 빌드 프로세스</span><span class="dim">IDE 빌드가 끝났는데 남은 것 · 빌드 중 아니면 지워도 됨</span></h2><table id="orphans"></table></section>
<section><h2><span>🔥 CPU Top</span><span class="dim">ps %CPU · 100% = 코어 1개</span></h2><table id="cpu"></table></section>
<section><h2><span>🧠 메모리 Top</span><span class="dim">RSS</span></h2><table id="mem"></table></section>
<section class="full"><h2><span>🔌 LISTEN 포트</span><span class="dim">파란 태그 = 자주 쓰는 개발 포트 · <label><input type="checkbox" id="eph" style="width:auto"> 임시 포트(49152+) 보기</label></span></h2><table id="ports"></table></section>
</main><div id="toast"></div>
<script>
const T="__TOKEN__";let S=null;
const $=s=>document.querySelector(s);
const esc=s=>String(s).replace(/[&<>"]/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;"}[c]));
const gb=m=>m>=1024?(m/1024).toFixed(1)+" GB":m.toFixed(0)+" MB";
function toast(m){const t=$("#toast");t.textContent=m;t.classList.add("on");clearTimeout(t._h);t._h=setTimeout(()=>t.classList.remove("on"),2500)}
function spark(a){if(!a||a.length<2)return"";const w=60,h=16,mx=Math.max(100,...a);
 const pts=a.map((v,i)=>`${(i/(a.length-1)*w).toFixed(1)},${(h-v/mx*h).toFixed(1)}`).join(" ");
 return `<svg width="${w}" height="${h}"><polyline fill="none" stroke="#6aa8ff" stroke-width="1.5" points="${pts}"/></svg>`}
function btns(pid,mine){const d=mine?"":"disabled title='다른 사용자 프로세스'";
 return `<button class="k9" ${d} onclick="kill(${pid},true)">kill</button>`}
async function kill(pid,force){
 const p=S.procs.find(x=>x.pid===pid);const nm=p?(p.java||p.name):pid;
 if(!confirm(`kill -9 ${pid}\n${nm}\n\n강제 종료할까요?`))return;
 const r=await fetch("/api/kill",{method:"POST",headers:{"X-Token":T,"Content-Type":"application/json"},body:JSON.stringify({pid,force})}).then(r=>r.json());
 toast((r.ok?"✅ ":"❌ ")+r.msg);setTimeout(load,800)}
function match(p,q){if(!q)return true;q=q.toLowerCase();return (p.args||"").toLowerCase().includes(q)||String(p.pid)==q||(p.java||"").toLowerCase().includes(q)}
function procRows(list,key){
 const head=`<tr><th>PID</th><th>프로세스</th><th class="num">CPU</th><th></th><th class="num">MEM</th><th>실행시간</th><th></th></tr>`;
 if(!list.length)return head+`<tr><td colspan=7 class="empty">없음</td></tr>`;
 return head+list.map(p=>{const c=Math.min(p.cpu,400)/4,col=p.cpu>=150?"var(--hot)":p.cpu>=60?"var(--warn)":"var(--ok)";
  return `<tr class="${p.hot?"hot":""}"><td>${p.pid}</td><td class="cmd" title="${esc(p.args)}">${esc(p.java||p.name)}${p.hot?'<span class="tag t-hot">HOT</span>':""}</td>
  <td class="num">${p.cpu.toFixed(1)}%<span class="bar"><i style="width:${c}%;background:${col}"></i></span></td><td>${spark(p.spark)}</td>
  <td class="num">${gb(p.mem_mb)}</td><td class="dim">${esc(p.etime)}</td><td>${btns(p.pid,p.mine)}</td></tr>`}).join("")}
function render(){
 if(!S)return;const q=$("#q").value.trim(),mine=$("#mine").checked;
 $("#ts").textContent="갱신 "+new Date(S.ts*1000).toLocaleTimeString();
 const ps=S.procs.filter(p=>p.pid!==0&&(!mine||p.mine)&&match(p,q));
 $("#cpu").innerHTML=procRows([...ps].sort((a,b)=>b.cpu-a.cpu).slice(0,15));
 $("#mem").innerHTML=procRows([...ps].sort((a,b)=>b.mem_mb-a.mem_mb).slice(0,15));
 const eph=$("#eph").checked;
 const pr=S.ports.filter(e=>(!mine||e.mine)&&(eph||!e.ephemeral)&&(!q||String(e.port).includes(q)||String(e.pid)==q||e.label.toLowerCase().includes(q.toLowerCase())))
  .sort((a,b)=>(b.dev-a.dev)||(a.port-b.port));
 $("#ports").innerHTML=`<tr><th>포트</th><th>PID</th><th>프로세스</th><th>주소</th><th>실행시간</th><th></th></tr>`+
  (pr.length?pr.map(e=>`<tr class="${e.dup_port?"hot":""}"><td><b>${e.port}</b>${e.dev?'<span class="tag t-dev">dev</span>':""}${e.dup_port?'<span class="tag t-dup">중복</span>':""}</td>
  <td>${e.pid}</td><td class="cmd">${esc(e.label)}</td><td class="dim">${esc(e.addr)}</td><td class="dim">${esc(e.etime)}</td><td>${btns(e.pid,e.mine)}</td></tr>`).join("")
  :`<tr><td colspan=6 class="empty">없음</td></tr>`);
 groups("dupes");groups("orphans")}
const OPEN=new Set();
function groups(key){const list=S[key]||[];
 $("#"+key+"Wrap").style.display=list.length?"":"none";
 $("#"+key).innerHTML=`<tr><th>앱</th><th>PID</th><th>서버 포트</th><th class="num">CPU</th><th class="num">MEM</th><th>실행시간</th><th></th></tr>`+
  list.map((g,gi)=>{const id=key+g.label,tot=g.procs.reduce((s,p)=>s+p.mem_mb,0),open=OPEN.has(id),shown=open?g.procs:g.procs.slice(0,3);
   const head=`<tr><td colspan=4><b>${esc(g.label)}</b> <span class='tag t-dup'>×${g.procs.length}</span> <span class="dim">합계 ${gb(tot)} · ${esc(g.reason)}</span>
    ${g.procs.length>3?`<button onclick="tog('${key}',${gi})">${open?"접기":"모두 보기"}</button>`:""}</td><td colspan=2></td>
    <td><button class="k9" onclick="killGroup('${key}',${gi})">전체 kill</button></td></tr>`;
   return head+shown.map(p=>`<tr><td class="dim">└</td><td>${p.pid}</td><td>${p.ports.join(", ")||'<span class="dim">없음</span>'}</td>
    <td class="num">${p.cpu.toFixed(1)}%</td><td class="num">${gb(p.mem_mb)}</td><td class="dim">${esc(p.etime)}</td><td>${btns(p.pid,true)}</td></tr>`).join("")}).join("")}
function tog(key,gi){const id=key+S[key][gi].label;OPEN.has(id)?OPEN.delete(id):OPEN.add(id);render()}
async function killGroup(key,gi){const g=S[key][gi];
 if(!confirm(`${g.label}\n프로세스 ${g.procs.length}개 전부 kill -9 할까요?`))return;
 let ok=0;for(const p of g.procs){const r=await fetch("/api/kill",{method:"POST",headers:{"X-Token":T,"Content-Type":"application/json"},body:JSON.stringify({pid:p.pid,force:true})}).then(r=>r.json());if(r.ok)ok++}
 toast(`✅ ${ok}/${g.procs.length}개 kill 보냄`);setTimeout(load,800)}
async function load(){try{S=await fetch("/api/state",{headers:{"X-Token":T}}).then(r=>r.json());render()}catch(e){$("#ts").textContent="연결 끊김"}}
$("#q").oninput=render;$("#mine").onchange=render;$("#eph").onchange=render;load();setInterval(load,2000);
</script></body></html>"""


def main():
    ap = argparse.ArgumentParser(description="로컬 프로세스 감시 + kill")
    ap.add_argument("--port", type=int, default=9999)
    ap.add_argument("--cpu", type=float, default=150, help="이 %%CPU 이상 3회 연속이면 HOT (기본 150)")
    ap.add_argument("--mem-gb", type=float, default=4, help="이 GB 이상이면 HOT (기본 4)")
    ap.add_argument("--interval", type=float, default=2)
    ap.add_argument("--no-open", action="store_true")
    ap.add_argument("--no-notify", action="store_true")
    ap.add_argument("--idle-exit", action="store_true", help="2분 동안 요청이 없으면 종료")
    a = ap.parse_args()

    threading.Thread(target=sampler, args=(a.interval, a.cpu, a.mem_gb * 1024, not a.no_notify, a.idle_exit), daemon=True).start()
    srv = ThreadingHTTPServer(("127.0.0.1", a.port), Handler)
    url = f"http://127.0.0.1:{a.port}"
    print(f"devmon → {url}  (Ctrl+C 종료)")
    if not a.no_open:
        webbrowser.open(url)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
