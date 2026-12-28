/* Mesh-local contacts. Select one connected skin surface from the opening
 * motion. A resting seam, free teeth and detached eyebrows need different
 * tests: lip order at contact, then depth relative to the moving skin. */
#ifndef SKS_MESH_CONTACT_H
#define SKS_MESH_CONTACT_H

enum { CT_LIP, CT_FRONT, CT_LEFT, CT_RIGHT, CT_GROUPS };
enum { CT_JAW, CT_BROW_L, CT_BROW_R, CT_TOP, CT_BOTTOM, CT_TEETH, CT_SEEDS };
enum { CT_PAIRS=13, CT_PROBES=24, CT_VERTS=4096, CT_FACES=2048, CT_MOVES=360000 };
typedef struct { unsigned i[3]; } CtFace;
typedef struct { int v; float score; } CtPick;
typedef struct { int upper,lower; float range; } CtPair;
typedef struct {
    int count,probes[CT_PROBES],nf;
    CtFace faces[CT_FACES];
} CtSurface;
typedef struct { int v; LidPoint delta; } CtMove;
typedef struct { int channel,first,count; } CtShape;
typedef struct {
    int nv,np,nm,ns;
    CtPair pairs[CT_PAIRS];
    CtSurface skin[3]; /* teeth, left brow, right brow */
    LidPoint rest[CT_VERTS], pose[CT_VERTS], change[CT_VERTS], trial[CT_VERTS];
    CtMove *moves;
    CtShape *shapes;
} CtFit;
typedef struct {
    char keys[3][1024];
    int seed[CT_SEEDS];
    CtFit *fit;
} CtRequest;

static void ct_free(CtFit *f)
{
    if (f) { free(f->moves); free(f->shapes); free(f); }
}

static int ct_root(int *parent,int v)
{
    while (parent[v]!=v) { parent[v]=parent[parent[v]]; v=parent[v]; }
    return v;
}

/* Only unstreamed LOD0 triangle lists with local 16 bit indices. */
static CtFace *ct_faces(const MeshFormat *fmt,HANDLE file,uint64_t size,
                        const unsigned char *meta,uint64_t limit,uint64_t indices,
                        unsigned bytes,int nv,int *parent,int *count)
{
    uint64_t lod=mesh_u64(meta+fmt->lod);
    if (!lid_span(lod,64,limit) || !meta[lod] || meta[lod+6]) return NULL;
    uint64_t table=mesh_u64(meta+lod+56);
    if (!lid_span(table,8,limit)) return NULL;
    uint64_t level=mesh_u64(meta+table);
    if (!lid_span(level,16,limit)) return NULL;
    unsigned groups=mesh_u16(meta+level);
    uint64_t list=mesh_u64(meta+level+8);
    if (!groups || groups>256 || !lid_span(list,groups*8,limit) || bytes>8388608) return NULL;
    uint16_t *src=malloc(bytes);
    CtFace *out=calloc(bytes/6,sizeof *out);
    if (!src || !out || !mesh_read(file,size,indices,src,bytes)) goto bad;
    unsigned stride=fmt->blend==64 ? 24 : 32;
    for (unsigned g=0;g<groups;g++) {
        uint64_t p=mesh_u64(meta+list+8*g);
        if (!lid_span(p,16,limit) || !lid_span(p+16,meta[p+1]*stride,limit)) goto bad;
        for (unsigned s=0;s<meta[p+1];s++) {
            const unsigned char *item=meta+p+16+s*stride;
            if (item[2] || (fmt->blend==64 && item[1])) goto bad;
            const unsigned char *q=item+(stride==24 ? 4 : 8);
            unsigned n=mesh_u32(q),start=mesh_u32(q+4),base=mesh_u32(q+8);
            if (n%3 || base>=(unsigned)nv || !lid_span(start,n,bytes/2) || *count+n/3>bytes/6) goto bad;
            for (unsigned j=0;j<n;j+=3) {
                CtFace *tri=out+(*count)++;
                for (unsigned v=0;v<3;v++) {
                    unsigned i=base+src[start+j+v];
                    if (i>=(unsigned)nv) goto bad;
                    tri->i[v]=i;
                    if (v) parent[ct_root(parent,i)]=ct_root(parent,tri->i[0]);
                }
            }
        }
    }
    free(src);
    return out;
bad:
    free(src); free(out); return NULL;
}

static bool ct_seed(HANDLE file,uint64_t size,const LidBlock *blocks,unsigned nb,int key,
                    int nv,LidPoint *d,unsigned char *scratch)
{
    memset(d,0,nv*sizeof *d);
    for (unsigned i=0;i<nb;i++) {
        const LidBlock *b=blocks+i;
        unsigned col=(unsigned)key-b->first;
        if (col>=b->count) continue;
        if (!mesh_read(file,size,b->offset+8*col*b->rows,scratch,8*b->rows)) return false;
        unsigned row=0;
        for (unsigned j=0;j<b->nruns;j++) {
            const unsigned char *r=b->runs+16*j;
            unsigned first=mesh_u32(r),count=mesh_u32(r+8);
            for (unsigned k=0;k<count;k++) d[first+k]=lid_unpack(mesh_u32(scratch+8*row++),b->scale);
        }
    }
    return true;
}

static int ct_skin(const LidPoint *x,const LidPoint *d,int nv,int *parent,int *votes,CtFit *fit)
{
    float up=0,down=0;
    for (int i=0;i<nv;i++) {
        if (!isfinite(x[i].x) || !isfinite(x[i].y) || !isfinite(x[i].z) ||
            fabsf(x[i].x)>1000 || fabsf(x[i].y)>1000 || fabsf(x[i].z)>1000) return -1;
        up=fmaxf(up,d[i].y); down=fminf(down,d[i].y);
        parent[i]=ct_root(parent,i);
    }
    if (up<0.0001f || down>-0.0001f || up-down>0.25f) return -1;
    up*=0.28f; down*=0.28f;
    for (int i=0;i<nv;i++) {
        if (d[i].y>up) votes[2*parent[i]]++;
        if (d[i].y<down) votes[2*parent[i]+1]++;
    }
    int skin=-1,best=7;
    for (int i=0;i<nv;i++) {
        int a=votes[2*i],b=votes[2*i+1],score=a<b?a:b;
        if (score>best) { best=score; skin=i; }
    }
    if (skin<0) return -1;
    int hi[2048],lo[2048],nh=0,nl=0;
    for (int i=0;i<nv;i++) if (parent[i]==skin) {
        if (nh>=2048 || nl>=2048) return -1;
        if (d[i].y>up) hi[nh++]=i;
        if (d[i].y<down) lo[nl++]=i;
    }
    /* Pair nearby seam vertices that separate on jaw opening. Keep the
     * front edge in each strip and never pair a lip with the teeth. */
    CtPair pairs[2048];
    int n=0;
    float left=INFINITY,right=-INFINITY;
    for (int i=0;i<nh;i++) {
        int a=hi[i],match=-1;
        float nearest=INFINITY;
        for (int j=0;j<nl;j++) {
            int b=lo[j];
            float dx=x[a].x-x[b].x,dy=x[a].y-x[b].y,dz=x[a].z-x[b].z;
            float dist=dx*dx+dy*dy+dz*dz;
            if (dist<nearest) { nearest=dist; match=b; }
        }
        if (match<0) continue;
        float travel=d[a].y-d[match].y, gap=x[a].y-x[match].y;
        if (nearest>0.01f*travel*travel || gap< -0.025f*travel || gap>0.08f*travel) continue;
        left=fminf(left,x[a].x); right=fmaxf(right,x[a].x);
        pairs[n++]=(CtPair){a,match,travel};
    }
    if (n<5 || right-left<up) return -1;
    for (int bin=0;bin<CT_PAIRS;bin++) {
        int winner=-1;
        for (int i=0;i<n;i++) {
            float x0=(x[pairs[i].upper].x-left)/(right-left);
            if ((int)(x0*(CT_PAIRS-1)+0.5f)!=bin) continue;
            if (winner<0 || x[pairs[i].upper].z>x[pairs[winner].upper].z) winner=i;
        }
        if (winner>=0) fit->pairs[fit->np++]=pairs[winner];
    }
    return fit->np>=5 ? skin : -1;
}

/* Select front teeth and moving brow vertices, independently of material
 * names. The marker shape only identifies vertices. It is never played. */
static void ct_probes(CtSurface *s,int seed,const LidPoint *x,const LidPoint *d,int nv,
                      const int *parent,int skin)
{
    bool tooth=seed>=CT_TOP;
    float lo=INFINITY,hi=-INFINITY,bot=INFINITY,top=-INFINITY,front=-INFINITY;
    int affected=0;
    for (int i=0;i<nv;i++) if (fabsf(d[i].x)+fabsf(d[i].y)+fabsf(d[i].z)>0.0003f && parent[i]!=skin) {
        lo=fminf(lo,x[i].x); hi=fmaxf(hi,x[i].x);
        bot=fminf(bot,x[i].y); top=fmaxf(top,x[i].y); front=fmaxf(front,x[i].z);
        affected++;
    }
    if (affected<6 || affected>4096 || hi-lo<0.001f || hi-lo>0.25f) return;
    CtPick pick[CT_PROBES]={0};
    int cols=tooth?6:8;
    for (int i=0;i<nv;i++) {
        if (parent[i]==skin || fabsf(d[i].x)+fabsf(d[i].y)+fabsf(d[i].z)<=0.0003f) continue;
        float h=(x[i].x-lo)/(hi-lo),v=(x[i].y-bot)/fmaxf(0.00001f,top-bot);
        if (tooth && front-x[i].z>(hi-lo)*0.19f) continue;
        if (!tooth && d[i].y>=-0.0003f) continue;
        int col=(int)(h*(cols-0.001f)),row=(int)(v*(tooth?1.999f:2.999f));
        int bin=col+row*cols;
        if (bin<0 || bin>=CT_PROBES) continue;
        float score=tooth ? x[i].z-front : -x[i].y;
        if (!pick[bin].v || score>pick[bin].score) pick[bin]=(CtPick){i+1,score};
    }
    for (int i=0;i<CT_PROBES && s->count<CT_PROBES;i++)
        if (pick[i].v) s->probes[s->count++]=pick[i].v-1;
}

static bool ct_region(CtSurface *s,const LidPoint *x,int skin,const int *parent,
                      CtFace *faces,int nf,int *map,float reach)
{
    if (s->count<3) { s->count=0; return true; }
    float l=INFINITY,r=-INFINITY,b=INFINITY,t=-INFINITY,z=INFINITY;
    for (int j=0;j<s->count;j++) {
        int i=s->probes[j];
        l=fminf(l,x[i].x); r=fmaxf(r,x[i].x); b=fminf(b,x[i].y); t=fmaxf(t,x[i].y);
        z=fminf(z,x[i].z); map[i]=1;
    }
    for (int j=0;j<nf;j++) {
        CtFace face=faces[j];
        if (parent[face.i[0]]!=skin) continue;
        unsigned outside=31;
        for (int k=0;k<3;k++) {
            LidPoint p=x[face.i[k]];
            outside&=(p.x<l-reach) | ((p.x>r+reach)<<1) | ((p.y<b-reach)<<2) |
                     ((p.y>t+reach)<<3) | ((p.z<z-reach)<<4);
        }
        if (outside) continue;
        if (s->nf==CT_FACES) return false;
        s->faces[s->nf++]=face;
        for (int k=0;k<3;k++) map[face.i[k]]=1;
    }
    return true;
}

static bool ct_shapes(CtFit *f,HANDLE file,uint64_t size,const LidBlock *blocks,unsigned nb,
                      int *map,unsigned char *scratch)
{
    unsigned capacity=0;
    for (unsigned i=0;i<nb;i++) {
        const LidBlock *b=blocks+i;
        int rows[CT_VERTS],indices[CT_VERTS],n=0;
        unsigned row=0;
        for (unsigned j=0;j<b->nruns;j++) {
            const unsigned char *r=b->runs+16*j;
            unsigned first=mesh_u32(r),count=mesh_u32(r+8);
            for (unsigned v=first;v<first+count;v++,row++) if (map[v]>=0) {
                if (n>=CT_VERTS) return false;
                rows[n]=(int)row; indices[n++]=map[v];
            }
        }
        if (!n) continue;
        unsigned off=rows[0],bytes=8*(rows[n-1]-off)+4;
        for (unsigned c=0;c<b->count;c++) {
            if (!mesh_read(file,size,b->offset+8*(c*b->rows+off),scratch,bytes)) return false;
            int start=f->nm;
            for (int k=0;k<n;k++) {
                uint32_t word=mesh_u32(scratch+8*(rows[k]-off));
                if (word==(1023u|(511u<<11)|(1023u<<21))) continue;
                LidPoint d=lid_unpack(word,b->scale);
                if (fabsf(d.x)+fabsf(d.y)+fabsf(d.z)<0.000005f) continue;
                if (f->nm>=CT_MOVES) return false;
                if ((unsigned)f->nm>=capacity) {
                    capacity=capacity?capacity*2:2048;
                    if (capacity>CT_MOVES) capacity=CT_MOVES;
                    CtMove *m=realloc(f->moves,capacity*sizeof *m);
                    if (!m) return false;
                    f->moves=m;
                }
                f->moves[f->nm++]=(CtMove){indices[k],d};
            }
            if (start!=f->nm) {
                if (f->ns>=8192) return false;
                f->shapes[f->ns++]=(CtShape){b->first+c+1,start,f->nm-start};
            }
        }
    }
    return f->ns>0;
}

static CtFit *ct_build(const CtRequest *request,const MeshFormat *fmt,HANDLE file,uint64_t size,
                       const unsigned char *meta,uint64_t limit,uint64_t indices,unsigned bytes,
                       const LidPoint *x,LidPoint *d,int nv,const LidBlock *blocks,unsigned nb,
                       unsigned char *scratch)
{
    int *temp=calloc(4*nv,sizeof(int)),nf=0;
    CtFit *f=calloc(1,sizeof *f);
    CtFace *faces=NULL;
    if (!f || !temp) goto bad;
    int *map=temp+nv,*votes=map+nv;
    for (int i=0;i<nv;i++) temp[i]=i;
    faces=ct_faces(fmt,file,size,meta,limit,indices,bytes,nv,temp,&nf);
    if (!faces || !ct_seed(file,size,blocks,nb,request->seed[CT_JAW],nv,d,scratch)) goto bad;
    int skin=ct_skin(x,d,nv,temp,votes,f);
    if (skin<0) goto bad;
    float reach=0;
    for (int i=0;i<f->np;i++) {
        CtPair p=f->pairs[i];
        map[p.upper]=map[p.lower]=1;
        reach=fmaxf(reach,p.range);
    }
    /* Some compact meshes kept just the tooth-width sculpt. Use it as
     * a marker, separating arches by their motion during the opening. */
    if (request->seed[CT_TEETH]>=0 && request->seed[CT_TOP]<0 && request->seed[CT_BOTTOM]<0) {
        for (int i=0;i<nv;i++) votes[i]=(d[i].y>0.0003f)-(d[i].y< -0.0003f);
        for (int dir=-1;dir<=1;dir+=2) {
            if (!ct_seed(file,size,blocks,nb,request->seed[CT_TEETH],nv,d,scratch)) goto bad;
            for (int i=0;i<nv;i++) if (votes[i]!=dir) d[i]=(LidPoint){0};
            ct_probes(&f->skin[0],CT_TEETH,x,d,nv,temp,skin);
        }
    }
    for (int i=1;i<CT_TEETH;i++) if (request->seed[i]>=0) {
        if (!ct_seed(file,size,blocks,nb,request->seed[i],nv,d,scratch)) goto bad;
        ct_probes(&f->skin[i>=CT_TOP?0:i],i,x,d,nv,temp,skin);
    }
    for (int i=0;i<3;i++)
        if (!ct_region(f->skin+i,x,skin,temp,faces,nf,map,reach*1.25f)) goto bad;
    for (int i=0;i<nv;i++) {
        if (!map[i]) { map[i]=-1; continue; }
        if (f->nv>=CT_VERTS) goto bad;
        f->rest[f->nv]=x[i]; map[i]=f->nv++;
    }
    for (int i=0;i<f->np;i++) {
        CtPair *p=f->pairs+i;
        p->upper=map[p->upper]; p->lower=map[p->lower];
    }
    for (int i=0;i<3;i++) {
        CtSurface *s=f->skin+i;
        for (int j=0;j<s->count;j++) s->probes[j]=map[s->probes[j]];
        for (int j=0;j<s->nf;j++) for (int k=0;k<3;k++) s->faces[j].i[k]=map[s->faces[j].i[k]];
    }
    f->shapes=calloc(8192,sizeof *f->shapes);
    if (!f->shapes || !ct_shapes(f,file,size,blocks,nb,map,scratch)) goto bad;
    free(temp); free(faces);
    return f;
bad:
    free(temp); free(faces); ct_free(f);
    return NULL;
}

static void ct_add(LidPoint *p,LidPoint d,float w)
{
    p->x+=w*d.x; p->y+=w*d.y; p->z+=w*d.z;
}

/* Preserve any positive opening. Only stop an inward movement at the
 * first crossing of paired lips that still meet in the other two axes. */
static float ct_lip_limit(const CtFit *f)
{
    float scale=1;
    for (int j=0;j<f->np;j++) {
        CtPair pair=f->pairs[j];
        int a=pair.upper,b=pair.lower;
        float gap=f->pose[a].y-f->pose[b].y;
        float closing=f->change[b].y-f->change[a].y;
        if (gap>=-0.000025f || closing<=0.00001f) continue;
        float back=fminf(1,-gap/closing);
        float x=f->pose[a].x-f->pose[b].x-back*(f->change[a].x-f->change[b].x);
        float z=f->pose[a].z-f->pose[b].z-back*(f->change[a].z-f->change[b].z);
        if (x*x+z*z<=0.04f*pair.range*pair.range) scale=fminf(scale,1-back);
    }
    return scale;
}

/* Project the moving point onto front-facing skin triangles. With no skin
 * covering this point an exposed tooth is allowed. Negative means clipping. */
static float ct_clearance(const CtSurface *s,const LidPoint *p,int j,bool tooth)
{
    LidPoint q=p[s->probes[j]];
    float front=-INFINITY;
    for (int n=0;n<s->nf;n++) {
        const unsigned *id=s->faces[n].i;
        LidPoint a=p[id[0]],b=p[id[1]],c=p[id[2]];
        if ((q.x<a.x && q.x<b.x && q.x<c.x) || (q.x>a.x && q.x>b.x && q.x>c.x) ||
            (q.y<a.y && q.y<b.y && q.y<c.y) || (q.y>a.y && q.y>b.y && q.y>c.y)) continue;
        float ux=b.x-a.x,uy=b.y-a.y,vx=c.x-a.x,vy=c.y-a.y;
        float det=ux*vy-uy*vx;
        if (det<1e-9f) continue;
        float m=(q.x-a.x)*vy-(q.y-a.y)*vx,n2=ux*(q.y-a.y)-uy*(q.x-a.x);
        if (m<0 || n2<0 || m+n2>det) continue;
        float z=a.z+((b.z-a.z)*m+(c.z-a.z)*n2)/det;
        if (z>front) front=z;
    }
    if (!isfinite(front)) return INFINITY;
    return tooth?front-q.z:q.z-front;
}

static void ct_trial(CtFit *f,float scale)
{
    for (int i=0;i<f->nv;i++) {
        f->trial[i]=f->pose[i];
        ct_add(f->trial+i,f->change[i],scale-1);
    }
}

static float ct_limit(CtFit *f,int group)
{
    const CtSurface *s=&f->skin[group<=CT_FRONT?0:group-1];
    bool tooth=group<=CT_FRONT;
    float end=group==CT_LIP?ct_lip_limit(f):1;
    if (!s->count || !s->nf || end<=0) return end;
    const LidPoint *points=f->pose;
    if (end<1) { ct_trial(f,end); points=f->trial; }
    bool hit=false;
    for (int j=0;j<s->count;j++)
        if (ct_clearance(s,points,j,tooth)<-0.00005f) { hit=true; break; }
    if (!hit) return end;

    /* Do not change a sculpt or unrelated channels to repair an existing
     * intersection. Only constrain probes this expression can move through skin. */
    ct_trial(f,0);
    bool check[CT_PROBES],prior=false;
    for (int j=0;j<s->count;j++) {
        float base=ct_clearance(s,f->trial,j,tooth);
        check[j]=isfinite(base) && base>=0;
        if (base<0) prior=true;
    }
    float low=0,high=end;
    for (int step=0;step<=8;step++) {
        float w=step==0?end:0.5f*(low+high);
        ct_trial(f,w);
        bool safe=true;
        for (int j=0;j<s->count;j++) if (check[j] && ct_clearance(s,f->trial,j,tooth)<0) {
            safe=false; break;
        }
        if (safe) {
            if (!step) return end;
            low=w;
        } else high=w;
    }
    /* A pose can actually be lifting another part out of a sculpted
     * intersection. Reject the depth change if it makes that part worse. */
    if (prior) {
        float before=0,after=0;
        ct_trial(f,low);
        for (int j=0;j<s->count;j++) if (!check[j])
            after=fminf(after,ct_clearance(s,f->trial,j,tooth));
        ct_trial(f,end);
        for (int j=0;j<s->count;j++) if (!check[j])
            before=fminf(before,ct_clearance(s,f->trial,j,tooth));
        if (after<before-0.00005f) return end;
    }
    return low;
}

/* Only numeric weights cross the Lua boundary. Job geometry can be shared
 * between actors, so each call starts from the original mesh. */
static int l_ct_solve(lua_State *L)
{
    CtFit *f=*(CtFit **)luaL_checkudata(L,lua_upvalueindex(1),"SKS.FaceContact");
    if (!f) return 0;
    for (int k=1;k<=3;k++) luaL_checktype(L,k,LUA_TTABLE);
    memcpy(f->pose,f->rest,f->nv*sizeof(LidPoint));
    int enabled=0, total=0, active[64], groups[64];
    for (int j=0;j<f->ns;j++) {
        CtShape s=f->shapes[j];
        lua_rawgeti(L,1,s.channel); float w=(float)lua_tonumber(L,-1); lua_pop(L,1);
        if (!isfinite(w) || fabsf(w)>10) return 0;
        if (w==0) continue;
        for (int k=s.first;k<s.first+s.count;k++) {
            CtMove m=f->moves[k];
            ct_add(f->pose+m.v,m.delta,w);
        }
        lua_rawgeti(L,2,s.channel); int group=(int)lua_tointeger(L,-1); lua_pop(L,1);
        if (group>0 && group<=CT_GROUPS) {
            if (total>=64) return 0;
            enabled|=1<<(group-1);
            active[total]=j;
            groups[total++]=group-1;
        }
    }
    for (int group=0;group<CT_GROUPS;group++) {
        float scale=1;
        if (enabled&(1<<group)) {
            memset(f->change,0,f->nv*sizeof(LidPoint));
            bool any=false;
            for (int j=0;j<total;j++) {
                if (groups[j]!=group) continue;
                CtShape s=f->shapes[active[j]];
                lua_rawgeti(L,3,s.channel); float dw=(float)lua_tonumber(L,-1); lua_pop(L,1);
                if (!isfinite(dw) || fabsf(dw)>10) return 0;
                if (!dw) continue;
                any=true;
                for (int k=s.first;k<s.first+s.count;k++) {
                    CtMove m=f->moves[k];
                    ct_add(f->change+m.v,m.delta,dw);
                }
            }
            if (any) scale=ct_limit(f,group);
            if (scale<1) {
                ct_trial(f,scale);
                memcpy(f->pose,f->trial,f->nv*sizeof(LidPoint));
            }
        }
        lua_pushnumber(L,scale);
    }
    return CT_GROUPS;
}

static int l_ct_gc(lua_State *L)
{
    CtFit **slot=luaL_checkudata(L,1,"SKS.FaceContact");
    ct_free(*slot); *slot=NULL;
    return 0;
}

static void ct_push(lua_State *L,CtRequest *req)
{
    CtFit *f=req->fit;
    if (!f) return;
    lua_newtable(L);
    lua_pushinteger(L,f->np); lua_setfield(L,-2,"lips");
    lua_pushinteger(L,f->skin[0].count); lua_setfield(L,-2,"teeth");
    lua_pushinteger(L,f->skin[1].count+f->skin[2].count); lua_setfield(L,-2,"brows");
    lua_newtable(L);
    for (int i=0;i<f->ns;i++) {
        lua_pushboolean(L,1);
        lua_rawseti(L,-2,f->shapes[i].channel);
    }
    lua_setfield(L,-2,"channels");
    CtFit **slot=lua_newuserdatauv(L,sizeof *slot,0);
    *slot=NULL;
    if (luaL_newmetatable(L,"SKS.FaceContact")) {
        lua_pushcfunction(L,l_ct_gc);
        lua_setfield(L,-2,"__gc");
    }
    lua_setmetatable(L,-2);
    *slot=f; req->fit=NULL;
    lua_pushcclosure(L,l_ct_solve,1);
    lua_setfield(L,-2,"solve");
    lua_setfield(L,-2,"contact");
}
#endif
