"""Wrapper macro: the SRAM turned by 90 degrees, all supplies brought to the pin side.
usage: wrap_ram.py $PDK/ihp-sg13cmos5l src/ram.   Writes ram256x8_r90.{gds,lef,cdl} and three .lib files.
Needs gdstk. The results contain files of the IHP Open PDK (Apache-2.0).
Coordinates: macro (x,y) -> (H-y, OY+x). Pin side = right."""
import gdstk, sys, re, os
PD,OUT=sys.argv[1:3]; N="RM_IHPSG13_1P_256x8_c3_bm_bist"; T="ram256x8_r90"
S=PD+"/libs.ref/sg13cmos5l_sram"
lef=open(f"{S}/lef/{N}.lef").read()
sx,sy=map(float,re.search(r"SIZE ([\d.]+) BY ([\d.]+)",lef).groups())
WID,HEI=81.12,238.14; OY=round((HEI-sx)/2/0.005)*0.005
STUB,GAP,SW,SP=1.25,0.30,2.10,1.00      # Metal4 finger, distance to the straps, strap width and spacing
V0=sy+STUB+GAP; straps={"VGND":(V0,V0+SW),"VPWR":(V0+SW+SP,V0+2*SW+SP)}
END=V0+2*SW+SP+0.10
M2,M2p,M2t=(10,0),(10,2),(10,25); M3,M3p,M3t=(30,0),(30,2),(30,25); V3=(49,0); M4=(50,0)
lib=gdstk.Library(); src=gdstk.read_gds(f"{S}/gds/{N}.gds")
for c in src.cells: lib.add(c)
top=lib.new_cell(T)
top.add(gdstk.Reference([c for c in src.cells if c.name==N][0],(sy,OY),rotation=3.141592653589793/2))
top.add(gdstk.rectangle((0,0),(WID,HEI),layer=189,datatype=4))
r=lambda x1,y1,x2,y2,l: top.add(gdstk.rectangle((round(x1,3),round(y1,3)),(round(x2,3),round(y2,3)),layer=l[0],datatype=l[1]))
def vias(x1,y1,x2,y2):
    p=0.48; e=0.05; nx=int((x2-x1-2*e-0.19)/p+1e-6)+1; ny=int((y2-y1-2*e-0.19)/p+1e-6)+1
    ox=round((x1+x2-(nx-1)*p-0.19)/2/0.005)*0.005; oy=round((y1+y2-(ny-1)*p-0.19)/2/0.005)*0.005
    for i in range(nx):
        for j in range(ny): r(ox+i*p,oy+j*p,ox+i*p+0.19,oy+j*p+0.19,V3)
    return nx*ny
pins={}; sig=[]
for m in re.finditer(r'PIN (\S+)\n(.*?)END \1\n',lef,re.S):
    rs=[tuple(map(float,q.split())) for q in re.findall(r'RECT ([\d. ]+);',m[2])]
    if '!' in m[1]: pins[m[1]]=rs
    else: sig.append((m[1],m[2],rs))
out=[f"VERSION 5.7 ;\nBUSBITCHARS \"<>\" ;\nDIVIDERCHAR \"/\" ;\n\nMACRO {T}\n  CLASS BLOCK ;\n  ORIGIN 0 0 ;\n  FOREIGN {T} 0 0 ;\n  SIZE {WID} BY {HEI} ;\n  SYMMETRY X Y ;"]
f=lambda *v:" ".join(f"{x:.3f}".rstrip('0').rstrip('.') for x in v)
for name,body,rs in sig:
    (x1,y1,x2,y2),=rs; assert y1==0
    a,b=OY+x1,OY+x2; r(sy-0.26,a,WID,b,M2); r(sy,a,WID,b,M2p)
    top.add(gdstk.Label(name,(WID-0.5,(a+b)/2),layer=M2t[0],texttype=M2t[1]))
    keep="\n".join("    "+l.strip() for l in body.splitlines() if re.match(r"\s*(DIRECTION|USE|ANTENNA)",l))
    out.append(f"  PIN {name}\n{keep}\n    PORT\n      LAYER Metal2 ;\n        RECT {f(sy,a,WID,b)} ;\n    END\n  END {name}")
port={"VPWR":[],"VGND":[]}; nv=0
for x1,y1,x2,y2 in pins["VSS!"]: assert (y1,y2)==(0,sy); port["VGND"].append((OY+x1,OY+x2))
arr={(a[0],a[2]):a for a in pins["VDDARRAY!"]}
for x1,y1,x2,y2 in pins["VDD!"]:
    port["VPWR"].append((OY+x1,OY+x2))
    if y2<sy:                                   # bridge to the VDDARRAY! column in line with it
        z=arr.pop((x1,x2)); r(sy-z[1]-0.05,OY+x1,sy-y2+0.05,OY+x2,M4)
assert not arr
for net,ys in port.items():
    rects=[]
    for a,b in sorted(ys):
        r(sy-0.05,a,sy+STUB,b,M4); r(sy+0.25,a,END,b,M3); r(sy+0.25,a,END,b,M3p); nv=vias(sy+0.25,a,sy+STUB,b)
        top.add(gdstk.Label(net,(END-0.5,(a+b)/2),layer=M3t[0],texttype=M3t[1]))
        rects.append(f"      LAYER Metal3 ;\n        RECT {f(sy+0.25,a,END,b)} ;")
    out.append(f"  PIN {net}\n    DIRECTION INOUT ;\n    USE {'POWER' if net=='VPWR' else 'GROUND'} ;\n"+"\n".join("    PORT\n"+q+"\n    END" for q in rects)+f"\n  END {net}")
out.append("  OBS\n"+"".join(f"    LAYER {l} ;\n      RECT 0 0 {f(x)} {HEI} ;\n" for l,x in (("Metal1",WID),("Metal2",sy-0.3),("Metal3",sy+0.02),("Metal4",V0-0.61)))+f"  END\nEND {T}\n\nEND LIBRARY\n")
os.makedirs(OUT,exist_ok=True); lib.write_gds(f"{OUT}/{T}.gds"); open(f"{OUT}/{T}.lef","w").write("\n".join(out))
for c in ("typ_1p20V_25C","slow_1p08V_125C","fast_1p32V_m55C"):
    t=open(f"{S}/lib/{N}_{c}.lib").read()
    t,k=re.subn(r"(cell\s*\(\s*\"?)"+N,r"\g<1>"+T,t); assert k==1; open(f"{OUT}/{T}_{c}.lib","w").write(t)
cdl=open(f"{S}/cdl/{N}.cdl").read(); ports=re.search(r"\.SUBCKT "+N+r" (.*)",cdl)[1].split()
sp=[p for p in ports if '!' not in p]; tie={"VDD!":"VPWR","VDDARRAY!":"VPWR","VSS!":"VGND"}
open(f"{OUT}/{T}.cdl","w").write(cdl+f"\n.SUBCKT {T} {' '.join(sp)} VPWR VGND\nXmacro {' '.join(tie.get(p,p) for p in ports)} / {N}\n.ENDS\n")
print("straps, from the wrapper's left edge:",{k:tuple(round(x,3) for x in v) for k,v in straps.items()},"stub end",round(END,3),"vias per stub",nv,"stubs",{k:len(v) for k,v in port.items()},"OY",OY)
