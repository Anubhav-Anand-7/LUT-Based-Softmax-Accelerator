import sys, re
import matplotlib; matplotlib.use("Agg")
import matplotlib.pyplot as plt

def parse_vcd(path):
    ids, vals, scope = {}, {}, []
    t = 0
    with open(path) as f:
        hdr = True
        for line in f:
            line = line.strip()
            if hdr:
                if line.startswith("$scope"):
                    scope.append(line.split()[2])
                elif line.startswith("$upscope"):
                    scope.pop()
                elif line.startswith("$var"):
                    p = line.split()
                    name = p[4]
                    full = ".".join(scope[1:] + [name]) if len(scope) > 1 else name
                    ids.setdefault(p[3], []).append((full, int(p[2])))
                    vals.setdefault(p[3], [(0, 'x')])
                elif line.startswith("$enddefinitions"):
                    hdr = False
                continue
            if not line or line[0] == '$': continue
            if line[0] == '#':
                t = int(line[1:]); continue
            if line[0] == 'b':
                v, i = line[1:].split(); vals[i].append((t, v))
            else:
                vals[line[1:]].append((t, line[0]))
    sig = {}
    for i, lst in ids.items():
        for name, w in lst:
            sig[name] = (w, vals[i])
    return sig

def at(tl, t):
    v = tl[0][1]
    for tt, vv in tl:
        if tt <= t: v = vv
        else: break
    return v

def ascii_name(v):
    try:
        n = int(v, 2); b = n.to_bytes((n.bit_length()+7)//8 or 1, 'big')
        return b.decode(errors='ignore').strip('\x00')
    except Exception: return "?"

STATES = {0:"IDLE",1:"MAX",2:"EXP",3:"SUM",4:"NORM",5:"DONE"}

def fmt(kind, v, w):
    if 'x' in v or 'z' in v: return "x"
    n = int(v, 2)
    if kind == "state": return STATES.get(n, str(n))
    if kind == "dec":
        return str(n - (1 << w) if n >> (w-1) else n)   # signed decimal
    if kind == "udec": return str(n)
    return f"{n:0{(w+3)//4}X}"

def draw(sig, rows, t0, t1, out, title):
    fig, axes = plt.subplots(len(rows), 1, figsize=(17, 0.55*len(rows)+1.2), sharex=True)
    for ax, (label, name, kind) in zip(axes, rows):
        w, tl = sig[name]
        pts = [(t0, at(tl, t0))] + [(tt, vv) for tt, vv in tl if t0 < tt < t1]
        ax.set_yticks([]); ax.set_ylabel(label, rotation=0, ha='right', va='center', fontsize=8)
        for s in ax.spines.values(): s.set_visible(False)
        if w == 1:
            xs, ys = [], []
            for i, (tt, vv) in enumerate(pts):
                y = 1 if vv == '1' else 0
                if xs: xs.append(tt); ys.append(ys[-1])
                xs.append(tt); ys.append(y)
            xs.append(t1); ys.append(ys[-1])
            ax.plot(xs, ys, color='tab:blue', lw=1.3, drawstyle='default'); ax.set_ylim(-0.2, 1.3)
        else:
            ax.set_ylim(0, 1)
            for i, (tt, vv) in enumerate(pts):
                end = pts[i+1][0] if i+1 < len(pts) else t1
                txt = ascii_name(vv) if kind == "ascii" else fmt(kind, vv, w)
                col = '#d6eaf8'
                if kind == "state": col = {"IDLE":'#eaeded',"MAX":'#fdebd0',"EXP":'#d5f5e3',"SUM":'#e8daef',"NORM":'#fadbd8',"DONE":'#d6eaf8'}.get(txt,'#fff')
                ax.fill_between([tt, end], 0.1, 0.9, color=col, ec='k', lw=0.6)
                if (end - tt) > (t1 - t0) * 0.012 or kind in ("state",):
                    ax.text((tt+end)/2, 0.5, txt, ha='center', va='center', fontsize=7)
        ax.set_xlim(t0, t1)
    axes[-1].set_xlabel("time (ps)  -  clock period = 10 ns")
    fig.suptitle(title, fontsize=11)
    fig.tight_layout(); fig.savefig(out, dpi=110); plt.close(fig)

ROWS = [
 ("clk","clk","b"),("rst_n","rst_n","b"),("start","start","b"),("busy","busy","b"),("done","done","b"),
 ("test","cur_test","ascii"),
 ("FSM state","w_state","state"),("counter","w_counter","udec"),
 ("data_in[0]","w_din0","dec"),("data_in[1]","w_din1","dec"),("data_in[2]","w_din2","dec"),("data_in[3]","w_din3","dec"),
 ("max_val","w_max_val","dec"),
 ("exp_buf[0]","w_exp0","hex"),("exp_buf[1]","w_exp1","hex"),("exp_buf[2]","w_exp2","hex"),("exp_buf[3]","w_exp3","hex"),
 ("sum_exp","w_sum_exp","udec"),
 ("out[0]","w_out0","udec"),("out[1]","w_out1","udec"),("out[2]","w_out2","udec"),("out[3]","w_out3","udec"),
]

def find_txn(sig, testname):
    w, tl = sig["cur_test"]; _, st = sig["start"]
    for tt, vv in tl:
        if ascii_name(vv) == testname:
            for t2, v2 in st:
                if t2 >= tt and v2 == '1': return t2
    raise SystemExit("test not found: " + testname)

if __name__ == "__main__":
    vcd, testname, out, title = sys.argv[1:5]
    sig = parse_vcd(vcd)
    ts = find_txn(sig, testname)
    draw(sig, ROWS, ts - 25000, ts + 215000, out, title)
