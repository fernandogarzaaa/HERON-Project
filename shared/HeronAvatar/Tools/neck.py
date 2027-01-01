"""Lifts the sculpted neckwear off a character into its own accessory file, so a saved outfit decides whether it is worn."""
import os,sys,shutil,json
from pxr import Usd,UsdGeom,UsdSkel,UsdShade,UsdUtils,Sdf,Gf,Vt
import numpy as np
from PIL import Image,ImageDraw,ImageFilter
from scipy.sparse import coo_matrix,diags
from scipy.sparse.linalg import spsolve
from comp import tri,comps
# the outline of each piece as seen from the front, in millimetres from (cx-.20,.76), and the cloth or fur that belongs under it
Q={'Fox':dict(piece='Tie',cx=0,out=[(184,113),(192,106),(205,107),(213,113),(211,133),(221,181),(201,231),(179,181),(188,134)],under=[(192,103),(202,100),(212,103),(216,118),(238,137),(246,140),(225,182),(201,234),(177,185),(153,138),(162,137),(185,118)],src=[(-.054,-.030,.648,.672)],calm=.5),
   'Frog':dict(piece='Tie',cx=.013,out=[(171,122),(181,115),(212,114),(233,124),(231,150),(228,160),(236,193),(231,222),(200,248),(166,222),(160,195),(172,160)],under=[(168,110),(233,110),(243,130),(243,247),(238,254),(162,254),(157,247),(157,130)],src=[(.056,.140,.46,.62)],role='Outfit',bulge=.003),
   'Owl':dict(piece='Bowtie',cx=.035,out=[(91,198),(102,190),(135,194),(180,208),(190,200),(215,202),(225,208),(255,192),(284,188),(292,198),(293,282),(286,290),(255,268),(222,238),(205,236),(186,240),(178,258),(150,276),(118,286),(104,283),(95,250)],under=[(62,202),(100,187),(140,190),(180,200),(215,202),(250,190),(290,186),(316,200),(292,262),(270,278),(205,311),(150,288),(92,262)],src=[(-.045,.080,.600,.632)],calm=.7),
   'Dragon':dict(piece='Bowtie',cx=.013,out=[(113,172),(122,163),(150,165),(185,182),(195,175),(218,178),(225,186),(262,163),(280,163),(286,180),(284,235),(276,240),(245,232),(222,215),(205,218),(190,214),(160,235),(128,240),(118,230)],under=[(125,149),(109,162),(103,192),(160,239),(205,275),(250,239),(301,195),(292,162),(275,149),(230,160),(205,165),(170,160)],src=[(-.015,.040,.598,.622),(-.105,-.055,.38,.46)],calm=.7)}
srgb=lambda a:np.where(a<=.04045,a/12.92,((a+.055)/1.055)**2.4)
def hsv(c):
    mx=c.max(1);mn=c.min(1);d=np.maximum(mx-mn,1e-6)
    h=np.where(mx==c[:,0],((c[:,1]-c[:,2])/d)%6,np.where(mx==c[:,1],(c[:,2]-c[:,0])/d+2,(c[:,0]-c[:,1])/d+4))*60
    return h,d/np.maximum(mx,1e-6),mx
def main(n):
    q=Q[n]; D=f'/tmp/uz/out/{n}'; s=Usd.Stage.Open(D+'/b.usdc'); m=next(UsdGeom.Mesh(p) for p in s.Traverse() if p.IsA(UsdGeom.Mesh))
    P=np.array(m.GetPointsAttr().Get()).astype(float); T,TF=tri(m); N=np.array(m.GetFaceVertexCountsAttr().Get()); I=np.array(m.GetFaceVertexIndicesAttr().Get()); o=np.concatenate([[0],np.cumsum(N)[:-1]])
    st=UsdGeom.PrimvarsAPI(m).GetPrimvar('st'); uv=np.array(st.ComputeFlattened()); uv=uv[I] if len(uv)==len(P) else uv
    fc=np.stack([np.add.reduceat(P[I][:,k],o)/N for k in range(3)],1); fu=np.stack([np.add.reduceat(uv[:,k],o)/N for k in range(2)],1)
    file={}
    for g in UsdGeom.Subset.GetAllGeomSubsets(m):
        mt=UsdShade.MaterialBindingAPI(g.GetPrim()).GetDirectBinding().GetMaterial(); sh=[UsdShade.Shader(p) for p in Usd.PrimRange(mt.GetPrim()) if p.IsA(UsdShade.Shader)]
        b=[x for x in sh if x.GetPrim().GetName()=='Principled_BSDF'][0]; out={}
        for k in('diffuseColor','normal'):
            z=b.GetInput(k); c=z.GetConnectedSource() if z else None
            if c:
                f=UsdShade.Shader(c[0]).GetInput('file'); out[k]=os.path.basename(f.Get().path) if f and f.Get() else None
        file[g.GetPrim().GetName()]=(np.array(g.GetIndicesAttr().Get()),out,mt.GetPath())
    col=np.zeros((len(N),3)); owner=np.empty(len(N),object); ims={}
    for k,(F,out,_) in file.items():
        owner[F]=k; t=out.get('diffuseColor')
        if not t or not len(F): continue
        im=ims.setdefault(t,np.asarray(Image.open(D+'/textures/'+t).convert('RGB')).astype(float)/255); H,Wd,_=im.shape; u=fu[F]%1
        col[F]=im[np.clip(((1-u[:,1])*H).astype(int),0,H-1),np.clip((u[:,0]*Wd).astype(int),0,Wd-1)]
    cx=q['cx']
    # look at the character straight from the front, half a millimetre a pixel
    R=.0005; X0,X1,H0,H1=cx-.20,cx+.20,.36,.76; Wp,Hp=int((X1-X0)/R),int((H1-H0)/R)
    tu=np.zeros((len(T),3),int); base=0
    for k in range(3,N.max()+1):
        f=np.where(N>=k)[0]; tu[base:base+len(f)]=np.stack([o[f],o[f]+k-2,o[f]+k-1],1); base+=len(f)
    V=P[T]; mid=V.mean(1); sel=(mid[:,0]>X0-.01)&(mid[:,0]<X1+.01)&(mid[:,2]>H0-.01)&(mid[:,2]<H1+.01)&(mid[:,1]<.02)&(owner[TF]!='BurnishedBrass'); fn=np.cross(V[:,1]-V[:,0],V[:,2]-V[:,0]); 
    dep=np.full(Wp*Hp,-9.); rgb=np.zeros((Wp*Hp,3)); own=np.full(Wp*Hp,-1); size=np.max(np.linalg.norm(V-np.roll(V,1,1),axis=2),1); lv=np.clip(np.ceil(size/(R*.7)),1,60).astype(int); ids=np.where(sel)[0]
    PX=[];DP=[];CO=[];OW=[]
    for L_ in np.unique(lv[ids]):
        t_=ids[lv[ids]==L_]; g=[(i/L_,j/L_) for i in range(L_+1) for j in range(L_+1-i)]; g=np.array(g); B=np.stack([1-g.sum(1),g[:,0],g[:,1]],1)
        q3=np.einsum('sb,tbk->tsk',B,V[t_]).reshape(-1,3); u=np.einsum('sb,tbk->tsk',B,uv[tu[t_]]).reshape(-1,2)%1; fo=TF[t_].repeat(len(g))
        ix=((q3[:,0]-X0)/R).astype(int); iy=((H1-q3[:,2])/R).astype(int); ok=(ix>=0)&(ix<Wp)&(iy>=0)&(iy<Hp); PX.append((iy*Wp+ix)[ok]); DP.append(-q3[ok,1]); OW.append(fo[ok])
        c=np.zeros((ok.sum(),3)); u=u[ok]; ff=owner[fo[ok]]
        for k in np.unique(ff.astype(str)):
            t=file[k][1].get('diffuseColor') if k in file else None
            if t: im=ims[t]; H,Wd,_=im.shape; mm=ff==k; c[mm]=im[np.clip(((1-u[mm,1])*H).astype(int),0,H-1),np.clip((u[mm,0]*Wd).astype(int),0,Wd-1)]
        CO.append(c)
    PX,DP,CO,OW=map(np.concatenate,(PX,DP,CO,OW)); od=np.argsort(DP,kind='stable'); dep[PX[od]]=DP[od]; rgb[PX[od]]=CO[od]; own[PX[od]]=OW[od]
    dep=dep.reshape(Hp,Wp); rgb=rgb.reshape(Hp,Wp,3); own=own.reshape(Hp,Wp)
    from scipy import ndimage as nd
    bad=dep<-1; ii=nd.distance_transform_edt(bad,return_distances=False,return_indices=True); dep=dep[tuple(ii)]; rgb=rgb[tuple(ii)]
    xx=X0+(np.arange(Wp)+.5)*R; hh=H1-(np.arange(Hp)+.5)*R
    im=Image.new('L',(Wp,Hp)); ImageDraw.Draw(im).polygon([(x_*2,y_*2) for x_,y_ in q['out']],fill=255); seen=nd.gaussian_filter(np.asarray(im)/255.,4)>.5
    ys,xs=np.where(seen); print('  seen',seen.sum(),'x',xx[xs.min()].round(3),xx[xs.max()].round(3),'h',hh[ys.max()].round(3),hh[ys.min()].round(3))
    if os.environ.get('SHOW'): v_=rgb.copy(); e=seen^nd.binary_erosion(seen,iterations=2); v_[e]=(1,0,1); Image.fromarray((v_*255).astype(np.uint8)).save(f'/tmp/uz/f_{n}.png')
    def grid(mask,z,step,skirt):
        "A cloth surface over the mask with a smooth outline. Returns points, texture places, triangles and outline."
        mk=nd.gaussian_filter(mask.astype(float),step)[step//2::step,step//2::step]>.5; gy,gx=np.where(mk); id_=-np.ones(mk.shape,int); id_[gy,gx]=np.arange(len(gy)); p=np.stack([gx*step+step//2,gy*step+step//2],1).astype(float)
        a_=id_[:-1,:-1];b_=id_[:-1,1:];c1=id_[1:,:-1];d_=id_[1:,1:]; t1=np.stack([a_,c1,b_],-1).reshape(-1,3); t2=np.stack([b_,c1,d_],-1).reshape(-1,3); t3=np.stack([a_,c1,d_],-1).reshape(-1,3); t4=np.stack([a_,d_,b_],-1).reshape(-1,3); f1=(t1>=0).all(1); f2=(t2>=0).all(1); tr=np.concatenate([t1[f1],t2[f2],t3[(t3>=0).all(1)&~f1&~f2],t4[(t4>=0).all(1)&~f1&~f2]])
        ed=np.concatenate([tr[:,[0,1]],tr[:,[1,2]],tr[:,[2,0]]]); key=ed[:,0]*10**7+ed[:,1]; rev=ed[:,1]*10**7+ed[:,0]; bd=ed[~np.isin(key,rev)]
        for _ in range(14):
            s_=np.zeros_like(p); k_=np.zeros(len(p)); 
            for a1,b1 in((0,1),(1,0)): np.add.at(s_,bd[:,a1],p[bd[:,b1]]); np.add.at(k_,bd[:,a1],1)
            h_=k_>0; p[h_]=p[h_]*.5+.5*s_[h_]/k_[h_][:,None]
        zz=nd.map_coordinates(z,[p[:,1],p[:,0]],order=1); pts=np.stack([X0+(p[:,0]+.5)*R,-zz,H1-(p[:,1]+.5)*R],1); used=np.unique(tr); mp=-np.ones(len(p),int); mp[used]=np.arange(len(used)); pts=pts[used]; p=p[used]; tr=mp[tr]; bd=mp[bd]
        if skirt:
            bv=np.unique(bd); q2=pts[bv].copy(); q2[:,1]+=skirt; cen=pts.mean(0); q2[:,0]+=(cen[0]-q2[:,0])*.03; m2=-np.ones(len(pts),int); m2[bv]=len(pts)+np.arange(len(bv)); tr=np.concatenate([tr,np.stack([bd[:,1],bd[:,0],m2[bd[:,0]]],1),np.stack([bd[:,1],m2[bd[:,0]],m2[bd[:,1]]],1)]); pts=np.concatenate([pts,q2]); p=np.concatenate([p,p[bv]])
        return pts,p,tr
    def normals(p,t):
        f_=np.cross(p[t[:,1]]-p[t[:,0]],p[t[:,2]]-p[t[:,0]]); w_=np.zeros_like(p); [np.add.at(w_,t[:,k],f_) for k in range(3)]; return w_/np.maximum(np.linalg.norm(w_,axis=1,keepdims=True),1e-12)
    def crop(mask,rgb_,path,inner=0):
        ys,xs=np.where(mask); y0,y1,x0,x1=ys.min()-6,ys.max()+7,xs.min()-6,xs.max()+7; ok=nd.binary_erosion(mask,iterations=inner) if inner else mask; ii=nd.distance_transform_edt(~ok,return_distances=False,return_indices=True); c=rgb_[tuple(ii)][y0:y1,x0:x1]
        Image.fromarray((np.clip(c,0,1)*255).astype(np.uint8)).resize(((x1-x0),(y1-y0)),Image.LANCZOS).save(path+'.png',optimize=True)
        l=nd.gaussian_filter(srgb(c)@[.2126,.7152,.0722],.7); l=(l-nd.gaussian_filter(l,9))/max(l.mean(),.02); gy_,gx_=np.gradient(l*2.2); nn=np.stack([-gx_,gy_,np.ones_like(l)],-1); nn/=np.linalg.norm(nn,axis=-1,keepdims=True); Image.fromarray(((nn*.5+.5)*255).astype(np.uint8)).save(path+'N.png',optimize=True)
        return lambda p:np.stack([(p[:,0]+.5-x0)/(x1-x0),1-(p[:,1]+.5-y0)/(y1-y0)],1)
    def paint(stage,mt_,name,rough):
        mt=UsdShade.Material.Define(stage,mt_); bs=UsdShade.Shader.Define(stage,mt_+'/Principled_BSDF'); bs.CreateIdAttr('UsdPreviewSurface'); bs.CreateInput('roughness',Sdf.ValueTypeNames.Float).Set(rough); mt.CreateSurfaceOutput().ConnectToSource(bs.ConnectableAPI(),'surface')
        rd=UsdShade.Shader.Define(stage,mt_+'/st'); rd.CreateIdAttr('UsdPrimvarReader_float2'); rd.CreateInput('varname',Sdf.ValueTypeNames.String).Set('st'); rd.CreateOutput('result',Sdf.ValueTypeNames.Float2)
        for key,fl in(('diffuseColor',name+'.png'),('normal',name+'N.png')):
            tx=UsdShade.Shader.Define(stage,mt_+'/'+key); tx.CreateIdAttr('UsdUVTexture'); tx.CreateInput('file',Sdf.ValueTypeNames.Asset).Set('./textures/'+fl); tx.CreateInput('st',Sdf.ValueTypeNames.Float2).ConnectToSource(rd.ConnectableAPI(),'result'); tx.CreateInput('sourceColorSpace',Sdf.ValueTypeNames.Token).Set('sRGB' if key[0]=='d' else 'raw')
            for a1 in 'ST': tx.CreateInput('wrap'+a1,Sdf.ValueTypeNames.Token).Set('repeat')
            if key=='normal': tx.CreateInput('scale',Sdf.ValueTypeNames.Float4).Set((2,2,2,1)); tx.CreateInput('bias',Sdf.ValueTypeNames.Float4).Set((-1,-1,-1,0))
            tx.CreateOutput('rgb',Sdf.ValueTypeNames.Float3); bs.CreateInput(key,Sdf.ValueTypeNames.Color3f if key[0]=='d' else Sdf.ValueTypeNames.Normal3f).ConnectToSource(tx.ConnectableAPI(),'rgb')
        return mt
    def pack(d):
        z_=d+'.usdz'; os.path.exists(z_) and os.remove(z_); cw=os.getcwd(); os.chdir(d); UsdUtils.CreateNewUsdzPackage('b.usdc',z_); os.chdir(cw); return os.path.getsize(z_)//1024
    # the piece itself
    A=f'/tmp/uz/out/{n}{q["piece"]}'; shutil.rmtree(A,ignore_errors=True); os.makedirs(A+'/textures')
    zt=dep.copy(); ok=nd.binary_erosion(seen,iterations=2); ii=nd.distance_transform_edt(~ok,return_distances=False,return_indices=True); zt=nd.gaussian_filter(dep[tuple(ii)],1.2)+.0015
    p,tp,tr=grid(seen,zt,2,.012); place=crop(seen,rgb,A+'/textures/Silk',3); a=Usd.Stage.CreateNew(A+'/b.usdc'); UsdGeom.SetStageUpAxis(a,'Z'); UsdGeom.SetStageMetersPerUnit(a,1); rt=UsdGeom.Xform.Define(a,'/Cast'); a.SetDefaultPrim(rt.GetPrim())
    am=UsdGeom.Mesh.Define(a,'/Cast/Piece'); am.CreatePointsAttr(Vt.Vec3fArray.FromNumpy(p.astype(np.float32))); am.CreateFaceVertexCountsAttr([3]*len(tr)); am.CreateFaceVertexIndicesAttr(Vt.IntArray.FromNumpy(tr.astype(np.int32).ravel())); am.CreateSubdivisionSchemeAttr('none'); am.CreateDoubleSidedAttr(True); am.CreateNormalsAttr(Vt.Vec3fArray.FromNumpy(normals(p,tr).astype(np.float32))); am.SetNormalsInterpolation('vertex')
    UsdGeom.PrimvarsAPI(am).CreatePrimvar('st',Sdf.ValueTypeNames.TexCoord2fArray,'vertex').Set(Vt.Vec2fArray.FromNumpy(place(tp).astype(np.float32))); UsdShade.MaterialBindingAPI.Apply(am.GetPrim()).Bind(paint(a,'/Cast/Silk','Silk',.82)); a.GetRootLayer().Save(); ka=pack(A)
    # what is under it: a clean piece of the same cloth or fur, taken from right beside it
    im=Image.new('L',(Wp,Hp)); ImageDraw.Draw(im).polygon([(x_*2,y_*2) for x_,y_ in q['under']],fill=255); inner_=nd.gaussian_filter(np.asarray(im)/255.,2)>.5; hole=nd.gaussian_filter((inner_|nd.binary_dilation(seen,iterations=9)).astype(float),2)>.5 if n=='Dragon' else inner_; ring=nd.gaussian_filter(nd.minimum_filter(dep,q.get('low',17)),4); 
    if q.get('cap'): ring=np.minimum(ring,q['cap'])
    z=ring.copy(); ii=nd.distance_transform_edt(hole,return_distances=False,return_indices=True); z[hole]=ring[tuple(ii)][hole]
    ys,xs=np.where(hole); y0,y1,x0,x1=ys.min()-2,ys.max()+3,xs.min()-2,xs.max()+3; zc=z[y0:y1,x0:x1]; hc=hole[y0:y1,x0:x1]
    id_=-np.ones(hc.shape,int); id_[hc]=np.arange(hc.sum()); iy,ix=np.where(hc); rows=[];cols=[]; rhs=np.zeros(len(iy))
    for dy,dx in((0,1),(1,0),(0,-1),(-1,0)):
        j=id_[iy+dy,ix+dx]; ok=j>=0; rows.append(np.where(ok)[0]); cols.append(j[ok]); rhs[~ok]+=zc[iy+dy,ix+dx][~ok]
    M=diags(np.full(len(iy),4.))-coo_matrix((np.ones(sum(map(len,rows))),(np.concatenate(rows),np.concatenate(cols))),shape=(len(iy),)*2); zc=zc.copy(); zc[hc]=spsolve(M.tocsc(),rhs); z[y0:y1,x0:x1]=zc
    bulge=q.get('bulge',.002); dt=nd.distance_transform_edt(hole); z=z+hole*bulge*(1-np.exp(-dt/25))+.0003; z=np.where(nd.binary_dilation(hole,iterations=2),z,dep)
    yy,xx_=np.mgrid[0:Hp,0:Wp]; ys,xs=np.where(hole); cl=[]
    for sx0,sx1,sh0,sh1 in q['src']:
        src=rgb[int((H1-sh1)/R):int((H1-sh0)/R),int((sx0-X0)/R):int((sx1-X0)/R)]; sl=np.median(src,(0,1)); low=np.stack([nd.gaussian_filter(src[...,k],12,mode='reflect') for k in range(3)],-1); src=np.clip((src-low)*(q.get('calm',1) if not cl else 1)+sl,0,1)
        tl=np.concatenate([src,src[:,::-1]],1); tl=np.concatenate([tl,tl[::-1]],0); cl.append(tl[(yy-ys.min())%tl.shape[0],(xx_-xs.min())%tl.shape[1]])
    clone=cl[0]
    if n=='Dragon': clone=np.where(inner_[...,None],cl[0],cl[1]); clone=clone*(1-.45*np.exp(-nd.distance_transform_edt(~inner_)/8)*(~inner_))[...,None]
    e_=nd.distance_transform_edt(inner_)+99.*(~inner_); dk=lambda x_,y_,r_:np.hypot(xx_/2-x_,yy/2-y_)/r_
    if n=='Frog':   # a knitted placket with covered buttons
        u=(xx_%29)/14.5-1; v=((yy+abs(u)*15)%25)/25; k=.62+.50*np.sin(np.pi*v)**.8*(1-.6*abs(u)**3); k*=np.where((e_>9)&(e_<12),.72,1); clone=np.median(clone[hole],0)*(k[...,None])*(1+(clone-clone[hole].mean(0))*.9)
        for y_ in(150,188,226): d_=dk(200,y_,10); a_=np.clip((1-d_)*6,0,1)[...,None]; sh=np.clip(1.35-d_,0,1)*.45; clone=clone*(1-sh[...,None]*(1-a_)); hol=np.min([dk(200+i_*2.2,y_+j_*2.2,1.0) for i_ in(-1,1) for j_ in(-1,1)],0); clone=clone*(1-a_)+a_*np.array([.60,.40,.24])*(1.12-.35*d_**4-.55*np.clip(1.3-hol,0,1))[...,None]
    if n=='Fox':    # a buttoned shirt
        clone=clone*(1-.16*np.exp(-((xx_/2-209)/.9)**2)-.07*np.exp(-((xx_/2-193)/.7)**2))[...,None]
        for y_ in(136,163,190): d_=dk(201,y_,4.2); a_=np.clip((1-d_)*4,0,1)[...,None]; sh=np.clip(1.5-d_,0,1)*.35; clone=clone*(1-sh[...,None]*(1-a_)); hol=np.min([dk(201+i_*1.2,y_,.6) for i_ in(-1,1)],0); clone=clone*(1-a_)+a_*np.array([.80,.62,.42])*(1.1-.3*d_**4-.6*np.clip(1.4-hol,0,1))[...,None]
    clone=np.clip(clone*(1-(.42 if n!='Frog' else .3)*np.exp(-e_/(9 if n!='Frog' else 3)))[...,None],0,1)
    if os.environ.get('SHOW'):
        for X_ in(cx,cx-.05):
            i_=int((X_-X0)/R); print(n,'col',round(X_,3),' '.join(f'{hh[r_]:.3f}:{dep[r_,i_]*1000:.0f}/{z[r_,i_]*1000:.0f}{"*" if hole[r_,i_] else ""}{"s" if seen[r_,i_] else ""}' for r_ in range(ys.min()-30,ys.max()+30,10)))
    place=crop(hole,clone,D+'/textures/Patch'); p2,tp2,tr2=grid(hole,z,3,0); w2=nd.binary_erosion(hole,iterations=2)
    # push what was there behind it
    ix=((P[:,0]-X0)/R).astype(int); iy=((H1-P[:,2])/R).astype(int); ok=(ix>=0)&(ix<Wp)&(iy>=0)&(iy<Hp)&(P[:,1]<0); hit=np.zeros(len(P),bool); hit[ok]=w2[iy[ok],ix[ok]]; lim=np.zeros(len(P)); lim[ok]=z[iy[ok],ix[ok]]; hit&=~np.isin(np.arange(len(P)),np.unique(np.concatenate([I[o[f]:o[f]+N[f]] for f in np.where(owner=='BurnishedBrass')[0]] or [np.array([-1])])))
    b=UsdSkel.BindingAPI(m.GetPrim()); JI=np.array(b.GetJointIndicesAttr().Get()).reshape(-1,4); JW=np.array(b.GetJointWeightsAttr().Get()).reshape(-1,4); hw=(JW*(JI==0)).sum(1); hit&=hw>.5
    P2=P.copy(); P2[hit,1]=np.maximum(P[hit,1],-(lim[hit]-.006)); print('  pushed',hit.sum(),'patch',len(p2),'piece',len(p),ka,'KB')
    n0=len(P); m.GetPointsAttr().Set(Vt.Vec3fArray.FromNumpy(np.concatenate([P2,p2]).astype(np.float32)))
    m.GetFaceVertexCountsAttr().Set(Vt.IntArray.FromNumpy(np.concatenate([N,np.full(len(tr2),3)]).astype(np.int32))); m.GetFaceVertexIndicesAttr().Set(Vt.IntArray.FromNumpy(np.concatenate([I,(tr2+n0).ravel()]).astype(np.int32)))
    ones=np.zeros((len(p2),4)); ones[:,0]=1; b.GetJointIndicesAttr().Set(Vt.IntArray.FromNumpy(np.concatenate([JI,np.zeros((len(p2),4),int)]).astype(np.int32).ravel())); b.GetJointWeightsAttr().Set(Vt.FloatArray.FromNumpy(np.concatenate([JW,ones]).astype(np.float32).ravel()))
    api=UsdGeom.PrimvarsAPI(m); nn2=normals(p2,tr2)
    na=m.GetNormalsAttr(); pr=api.GetPrimvar('normals'); pr=pr if pr and pr.HasValue() else None
    for pv in [x_ for x_ in api.GetPrimvarsWithValues() if 'skel' not in x_.GetName()]:
        if pv.GetInterpolation() not in('vertex','faceVarying','varying'): continue
        if pv.GetPrimvarName()=='st': vals,ext=np.array(pv.ComputeFlattened()),place(tp2)
        elif pv.GetPrimvarName()=='normals': vals,ext=np.array(pv.ComputeFlattened()),nn2
        else: print('  dropped',pv.GetName()); api.RemovePrimvar(pv.GetPrimvarName()); continue
        fv=len(vals)==len(I); ext=ext[tr2.ravel()] if fv else ext; vals=np.concatenate([vals,ext]).astype(np.float32)
        if pv.IsIndexed(): pv.BlockIndices()
        pv.Set(Vt.Vec2fArray.FromNumpy(vals) if vals.shape[1]==2 else Vt.Vec3fArray.FromNumpy(vals)); pv.SetInterpolation('faceVarying' if fv else 'vertex')
    if na.HasValue() and pr is None:
        vals=np.array(na.Get()); fv=len(vals)==len(I); na.Set(Vt.Vec3fArray.FromNumpy(np.concatenate([vals,nn2[tr2.ravel()] if fv else nn2]).astype(np.float32)))
    root_=file[next(iter(file))][2].GetParentPath(); nm='Patch'+q.get('role',''); mt=paint(s,str(root_.AppendChild(nm)),'Patch',.86)
    ng=UsdGeom.Subset.Define(s,m.GetPath().AppendChild(nm)); ng.CreateElementTypeAttr('face'); ng.CreateFamilyNameAttr('materialBind'); ng.CreateIndicesAttr(Vt.IntArray.FromNumpy(np.arange(len(N),len(N)+len(tr2)).astype(np.int32))); UsdShade.MaterialBindingAPI.Apply(ng.GetPrim()).Bind(mt)
    s.GetRootLayer().Export(D+'/c.usdc'); os.replace(D+'/c.usdc',D+'/b.usdc'); print('  body',pack(D),'KB','patch luma',float(np.median(srgb(clone[hole])@[.2126,.7152,.0722])))
if __name__=='__main__':
    for n in sys.argv[1:]: main(n)
