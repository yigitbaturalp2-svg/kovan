# Hız grafiğini üretir: python3 grafik.py hiz-olcum.json hiz.svg (hyperfine --export-json çıktısı)
import json,sys
b=json.load(open(sys.argv[1]))["results"]
ms=lambda r:r["measurements"]; avg=lambda r,k:sum(x[k]["value"] for x in ms(r))/len(ms(r)); t=[avg(r,"time_wall_clock")*1000 for r in b]; m=[avg(r,"memory_peak_resident")/2**20 for r in b]; cpu=[avg(r,"time_cpu")*1000 for r in b]; print("cpu",[round(x,1) for x in cpu])
rows=["Kovan (tüm tarama, tek süreç)","skillshare list --all","skillshare paneli: 1 yenileme (11 süreç)"]
W=760; left=250; bw=W-left-120; rh=30; gap=10
def panel(y0,title,vals,unit,fmt):
    mx=max(vals); s=f'<text x="0" y="{y0}" class="h">{title}</text>'
    for i,(n,v) in enumerate(zip(rows,vals)):
        y=y0+16+i*(rh+gap); w=max(4,bw*v/mx); c="k" if i==0 else "o"
        s+=f'<text x="{left-12}" y="{y+rh/2+5}" class="l" text-anchor="end">{n}</text>'
        s+=f'<rect x="{left}" y="{y}" width="{w:.1f}" height="{rh}" rx="4" class="{c}"><title>{n}: {fmt(v)} {unit}</title></rect>'
        s+=f'<text x="{left+w+8:.1f}" y="{y+rh/2+5}" class="v">{fmt(v)} {unit}</text>'
    return s
H=2*(30+3*(rh+gap))+60
svg=f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" font-family="-apple-system,Segoe UI,Helvetica,Arial,sans-serif">
<style>.bg{{fill:#fff}}.h{{font-size:15px;font-weight:600;fill:#191919}}.l{{font-size:13px;fill:#444}}.v{{font-size:13px;font-weight:600;fill:#191919}}.n{{font-size:11.5px;fill:#666}}.k{{fill:#257de0}}.o{{fill:#a8a8a8}}
@media (prefers-color-scheme: dark){{.bg{{fill:#0d1117}}.h,.v{{fill:#efefef}}.l{{fill:#c9c9c9}}.n{{fill:#9c9c9c}}.k{{fill:#338ced}}.o{{fill:#5e5e5e}}}}</style>
<rect class="bg" width="100%" height="100%" rx="8"/>
<g transform="translate(20,28)">
{panel(0,"Süre (düşük daha iyi)",t,"ms",lambda v:f"{v:.1f}" if v<20 else f"{v:.0f}")}
{panel(30+3*(rh+gap)+16,"Bellek, en yüksek RSS (düşük daha iyi)",m,"MB",lambda v:f"{v:.1f}")}
<text x="0" y="{H-40}" class="n">Aynı deneme verisi (4 ajan klasörü, 25 skill), hyperfine 20 tekrar, Apple M serisi, macOS. skillshare v0.37.1.</text>
</g></svg>'''
open(sys.argv[2],"w").write(svg)
print([round(x,1) for x in t],[round(x,1) for x in m])
