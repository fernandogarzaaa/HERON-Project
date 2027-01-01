#!/usr/bin/env python3
"""Look at a sculpted character (.usdz) the way a sculptor does, without a Mac or a GPU.

Draws one part of a model from four sides, twice: as bare grey shape under a side light (dents, creases, pits and
steps show here even when the cloth hides them), and with its cloth and the file's own normals (close to what the
app shows). Several files side by side make a before and after. `--slices` adds side cuts through the part, with
all files drawn over each other, so a dent is a line that dips and a fix is a line that moved.

    pip install usd-core numpy pillow
    python3 shapecheck.py out/bear before/Cocoa.usdz after/Cocoa.usdz
    python3 shapecheck.py out/bear after/Cocoa.usdz --open 0,0.7 --slices -0.03,0.016,0.065
    python3 shapecheck.py out/hat Fox.usdz --center 0,0.9,0.05 --half 0.2 --open 0

Writes out/bear-shape.png, out/bear-cloth.png and, with --slices, out/bear-slices.png. Rows are the files, once per
`--open` value; columns are front, three-quarter, low three-quarter and side. The defaults frame the muzzle of the
bear family and open its jaw the way the app does (hinge, drop and pitch from `CompanionBinding.cocoa`). Software
drawing: about 15 seconds a file. It is not the app's renderer: lamps, fur shader and camera differ, so the last look
is always a picture from the app itself.
"""
import argparse,io,os,tempfile,zipfile
import numpy as np
from PIL import Image,ImageDraw
from pxr import Usd,UsdGeom,UsdSkel

def y_up(P): return np.c_[P[:,0],P[:,2],-P[:,1]]
def load(path):
    d=tempfile.mkdtemp(); z=zipfile.ZipFile(path); z.extractall(d); s=Usd.Stage.Open(os.path.join(d,z.namelist()[0]))
    m=next(UsdGeom.Mesh(p) for p in s.Traverse() if p.IsA(UsdGeom.Mesh)); fix=y_up   # the companions store points with z up
    P=fix(np.array(m.GetPointsAttr().Get(),float)); Nn=fix(np.array(m.GetNormalsAttr().Get(),float))
    N=np.array(m.GetFaceVertexCountsAttr().Get()); I=np.array(m.GetFaceVertexIndicesAttr().Get()); o=np.r_[0,np.cumsum(N)[:-1]]
    T=np.concatenate([np.stack([I[o[N>k]],I[o[N>k]+k-1],I[o[N>k]+k]],1) for k in range(2,N.max())])
    uv=np.array(UsdGeom.PrimvarsAPI(m.GetPrim()).GetPrimvar('st').Get()); w=np.zeros(len(P))
    try:
        jb=UsdSkel.BindingAPI(m.GetPrim()); ji,jw=jb.GetJointIndicesPrimvar(),jb.GetJointWeightsPrimvar(); e=ji.GetElementSize()
        J=np.array(ji.Get()).reshape(-1,e); W=np.array(jw.Get(),float).reshape(-1,e)
        joints=[str(x).split('/')[-1] for x in UsdSkel.Skeleton(next(p for p in s.Traverse() if p.IsA(UsdSkel.Skeleton))).GetJointsAttr().Get()]
        w=(W*(J==joints.index('jaw'))).sum(1)
    except Exception: pass
    names=z.namelist(); pic=next((n for n in names if 'Face' in n and n.startswith('textures/')),None) or next((n for n in names if n.startswith('textures/')),None)
    col=np.full((len(P),3),190.)
    if pic and len(uv)==len(P):
        im=np.asarray(Image.open(io.BytesIO(z.read(pic))).convert('RGB'),float); H,Wd=im.shape[:2]; col=im[((1-uv[:,1])*H).astype(int).clip(0,H-1),(uv[:,0]*Wd).astype(int).clip(0,Wd-1)]
    if len(Nn)!=len(P): Nn=None
    return dict(P=P,Nn=Nn,T=T,w=w,col=col)
def opened(P,w,o,hinge,drop,pitch):
    a=o*pitch; R=np.array([[1,0,0],[0,np.cos(a),-np.sin(a)],[0,np.sin(a),np.cos(a)]]); return P+w[:,None]*((P-hinge)@R.T+hinge+[0,o*drop,0]-P)
def rot(yaw,pitch):
    cy,sy,cp,sp=np.cos(yaw),np.sin(yaw),np.cos(pitch),np.sin(pitch)
    return np.array([[1,0,0],[0,cp,-sp],[0,sp,cp]])@np.array([[cy,0,sy],[0,1,0],[-sy,0,cy]])
def vnorm(P,T):
    n=np.cross(P[T[:,1]]-P[T[:,0]],P[T[:,2]]-P[T[:,0]]); N=np.zeros_like(P)
    for k in range(3): np.add.at(N,T[:,k],n)
    return N/np.maximum(np.linalg.norm(N,axis=1),1e-12)[:,None]
def shade(N,R,L): L=np.array(L,float); L/=np.linalg.norm(L); return np.clip((N@R.T)@L,0,1)
def draw(P,T,col,R,c,half,S):
    Q=(P-c)@R.T; x=(Q[:,0]/half*.5+.5)*S; y=(.5-Q[:,1]/half*.5)*S; z=Q[:,2]; img=np.full((S,S,3),242.); zb=np.full((S,S),-9.)
    a,b,cc=T[:,0],T[:,1],T[:,2]
    ok=(np.minimum.reduce([x[a],x[b],x[cc]])<S)&(np.maximum.reduce([x[a],x[b],x[cc]])>0)&(np.minimum.reduce([y[a],y[b],y[cc]])<S)&(np.maximum.reduce([y[a],y[b],y[cc]])>0)
    for t in T[ok]:
        xs,ys,zs=x[t],y[t],z[t]; x0,x1=max(int(xs.min()),0),min(int(xs.max())+1,S-1); y0,y1=max(int(ys.min()),0),min(int(ys.max())+1,S-1)
        if x1<x0 or y1<y0: continue
        d=(ys[1]-ys[2])*(xs[0]-xs[2])+(xs[2]-xs[1])*(ys[0]-ys[2])
        if abs(d)<1e-12: continue
        gx,gy=np.meshgrid(np.arange(x0,x1+1)+.5,np.arange(y0,y1+1)+.5)
        u=((ys[1]-ys[2])*(gx-xs[2])+(xs[2]-xs[1])*(gy-ys[2]))/d; v=((ys[2]-ys[0])*(gx-xs[2])+(xs[0]-xs[2])*(gy-ys[2]))/d; w=1-u-v
        zz=u*zs[0]+v*zs[1]+w*zs[2]; m=(u>=-1e-4)&(v>=-1e-4)&(w>=-1e-4)&(zz>zb[y0:y1+1,x0:x1+1])
        if not m.any(): continue
        cl=u[...,None]*col[t[0]]+v[...,None]*col[t[1]]+w[...,None]*col[t[2]]; zb[y0:y1+1,x0:x1+1][m]=zz[m]; img[y0:y1+1,x0:x1+1][m]=cl[m]
    return Image.fromarray(img.clip(0,255).astype('uint8'))
def cut(P,T,x0):
    a=P[T]; s=a[:,:,0]-x0; m=(s.min(1)<0)&(s.max(1)>0); segs=[]
    for tri,ss in zip(a[m],s[m]):
        pts=[tri[i]+ss[i]/(ss[i]-ss[j])*(tri[j]-tri[i]) for i,j in((0,1),(1,2),(2,0)) if ss[i]*ss[j]<0]
        if len(pts)==2: segs.append((pts[0][1:],pts[1][1:]))
    return segs
VIEWS=[('front',0,0),('three-quarter',-.65,.05),('low three-quarter',.5,-.45),('side',-1.5708,0)]
INK=[(60,120,255),(220,30,30),(20,150,60),(150,60,200)]
def main():
    a=argparse.ArgumentParser(description=__doc__,formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument('out'); a.add_argument('files',nargs='+'); a.add_argument('--center',default='0.016,0.69,0.25'); a.add_argument('--half',type=float,default=.11)
    a.add_argument('--open',default='0,0.7'); a.add_argument('--hinge',default='0.02,0.703,0.194'); a.add_argument('--drop',type=float,default=-.0325); a.add_argument('--pitch',type=float,default=.068)
    a.add_argument('--slices',default=''); a.add_argument('--size',type=int,default=480); a.add_argument('--light',default='-0.35,0.55,0.75')
    g=a.parse_args(); f3=lambda s:np.array([float(v) for v in s.split(',')]); c,hinge,L=f3(g.center),f3(g.hinge),f3(g.light); opens=[float(v) for v in g.open.split(',')]; S=g.size
    os.makedirs(os.path.dirname(os.path.abspath(g.out)),exist_ok=True); models=[load(f) for f in g.files]; label=lambda f:'/'.join(f.split('/')[-2:])
    rows=len(g.files)*len(opens); shape=Image.new('RGB',(S*len(VIEWS),S*rows)); cloth=shape.copy(); r=0
    for o in opens:
        for f,m in zip(g.files,models):
            P=opened(m['P'],m['w'],o,hinge,g.drop,g.pitch); T=m['T']; k=P[T].mean(1); T=T[np.abs(k-c).max(1)<g.half*2.2]; G=vnorm(P,m['T']); N=m['Nn'] if m['Nn'] is not None else G
            for v,(vn,yaw,pitch) in enumerate(VIEWS):
                R=rot(yaw,pitch)
                for sheet,col in((shape,(35+215*shade(G,R,L))[:,None]*np.ones(3)),(cloth,m['col']*(.25+.85*shade(N,R,L))[:,None])):
                    im=draw(P,T,col,R,c,g.half,S); ImageDraw.Draw(im).text((6,4),f"{label(f)}  open {o}  {vn}",fill=(255,40,40)); sheet.paste(im,(v*S,r*S))
            r+=1
    shape.save(g.out+'-shape.png'); cloth.save(g.out+'-cloth.png'); print(g.out+'-shape.png',g.out+'-cloth.png')
    if g.slices:
        xs=[float(v) for v in g.slices.split(',')]; Z=700; win=g.half*.75; sh=Image.new('RGB',(Z*len(xs),Z*len(opens)),(255,255,255)); d=ImageDraw.Draw(sh)
        for r,o in enumerate(opens):
            for q,x0 in enumerate(xs):
                for i,(f,m) in enumerate(zip(g.files,models)):
                    P=opened(m['P'],m['w'],o,hinge,g.drop,g.pitch); at=lambda p:(q*Z+(p[1]-c[2]+win*.3)/(2*win)*Z+Z*.5-Z*.15,r*Z+(c[1]-p[0])/(2*win)*Z+Z*.5)
                    for p0,p1 in cut(P,m['T'],x0):
                        if abs(p0[0]-c[1])<win and abs(p0[1]-c[2])<win*1.3: d.line([at(p0),at(p1)],fill=INK[i%4],width=2)
                d.text((q*Z+8,r*Z+8),f"cut at x={x0}, open {o}. The face looks to the right. "+', '.join(f"{('blue','red','green','purple')[i%4]}={label(f)}" for i,f in enumerate(g.files)),fill=(0,0,0))
        sh.save(g.out+'-slices.png'); print(g.out+'-slices.png')
if __name__=='__main__': main()
