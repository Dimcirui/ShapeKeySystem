/* Read only the name remap and strings of loose character meshes. */
#ifndef SKS_MESH_NAMES_H
#define SKS_MESH_NAMES_H
#include <windows.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>
#include "lua.h"
#include "lauxlib.h"

typedef struct {
    const char *game, *roots[3];
    unsigned suffix, version, header_size, total, lod, bones, blend, remap, strings;
} MeshFormat;

static const MeshFormat mesh_formats[] = {
    {"MHRISE", {"player/mod/"}, 2109148288, 21091000, 128, 18,24,48,64,112,120},
    {"RE4", {"_chainsaw/character/", "_mercenaries/character/", "_anotherorder/character/"}, 221108797, 220822879, 168, 20,32,104,64,128,144},
    {"MHWILDS", {"art/model/character/"}, 241111606, 240704828, 176, 20,48,120,80,144,152},
    {"RE9", {"character/"}, 250925211, 250904410, 176, 20,48,120,80,144,152},
    {"ONIMUSHA_WOTS", {"art/model/character/"}, 260209350, 250203152, 176, 20,48,120,80,144,152}
};

static const MeshFormat *mesh_format(const char *game)
{
    for (size_t i=0; i<sizeof mesh_formats/sizeof *mesh_formats; i++)
        if (!_stricmp(game,mesh_formats[i].game)) return &mesh_formats[i];
    return NULL;
}

static const MeshFormat *active_mesh_format;

static bool mesh_is_rise(const MeshFormat *fmt)
{
    return fmt->suffix==2109148288;
}

static uint16_t mesh_u16(const void *p) { uint16_t v; memcpy(&v,p,2); return v; }
static uint32_t mesh_u32(const void *p) { uint32_t v; memcpy(&v,p,4); return v; }
static uint64_t mesh_u64(const void *p) { uint64_t v; memcpy(&v,p,8); return v; }

static bool mesh_path(const MeshFormat *fmt, const char *s, size_t len, wchar_t *path, size_t cap)
{
    if (len < 6 || len > 384 || memcmp(s+len-5,".mesh",5)) return false;
    bool allowed=false;
    for (unsigned i=0; i<3 && fmt->roots[i]; i++) {
        size_t n=strlen(fmt->roots[i]);
        if (len>n+5 && !memcmp(s,fmt->roots[i],n)) allowed=true;
    }
    if (!allowed) return false;
    for (size_t i=0; i<len-5; i++) {
        unsigned char c = s[i];
        if (!(c=='/' || c=='_' || c=='-' || (c>='a' && c<='z') || (c>='0' && c<='9')))
            return false;
        if (c=='/' && (s[i+1]=='/' || i==len-6)) return false;
    }
    DWORD n = GetModuleFileNameW(NULL,path,(DWORD)cap);
    if (!n || n>=cap) return false;
    wchar_t *file = wcsrchr(path,L'\\');
    if (!file) return false;
    size_t available = cap - (size_t)(++file-path);
    int written = swprintf(file,available,L"natives\\STM\\%hs.%u",s,fmt->suffix);
    if (written<=0 || (size_t)written>=available) return false;
    for (; *file; ++file) if (*file==L'/') *file=L'\\';
    return true;
}

static bool mesh_read(HANDLE f, uint64_t size, uint64_t off, void *p, DWORD len)
{
    LARGE_INTEGER pos;
    DWORD got=0;
    if (off>size || len>size-off) return false;
    pos.QuadPart=(LONGLONG)off;
    return SetFilePointerEx(f,pos,NULL,FILE_BEGIN) && ReadFile(f,p,len,&got,NULL) && got==len;
}

/* Returns a compact sequence of NUL-terminated UTF-8 strings in channel order. */
static char *mesh_decode(const MeshFormat *fmt, HANDLE f, uint64_t size, unsigned n)
{
    unsigned char header[176], materials, bone_count[4]={0};
    unsigned h=fmt->header_size;
    if (!n || n>8192 || size>UINT32_MAX || !mesh_read(f,size,0,header,h)) return NULL;
    uint32_t version=mesh_u32(header+4);
    if (memcmp(header,"MESH",4) || mesh_u32(header+8)!=size ||
        (version!=fmt->version && !(fmt->version==21091000 && version==21041600))) return NULL;
    unsigned total=mesh_u16(header+fmt->total);
    uint64_t lod=mesh_u64(header+fmt->lod), bones=mesh_u64(header+fmt->bones);
    uint64_t blend=mesh_u64(header+fmt->blend), remap=mesh_u64(header+fmt->remap);
    uint64_t strings=mesh_u64(header+fmt->strings);
    if (lod<h || lod>=size || blend<h || blend>=size || remap<h || strings<h ||
        !mesh_read(f,size,lod+1,&materials,1) ||
        (bones && (bones<h || !mesh_read(f,size,bones,bone_count,4))) ||
        total<n+materials || total-n-materials!=mesh_u32(bone_count)) return NULL;

    unsigned char *map=malloc(2*n+8*total);
    char *text=NULL, *out=NULL;
    if (!map || !mesh_read(f,size,remap,map,2*n) || !mesh_read(f,size,strings,map+2*n,8*total)) goto done;
    uint64_t first=size, end=0;
    for (unsigned i=0;i<n;i++) {
        unsigned id=mesh_u16(map+i*2);
        if (id>=total) goto done;
        uint64_t off=mesh_u64(map+2*n+8*id);
        if (off<strings+8*total || off>=size) goto done;
        if (off<first) first=off;
        if (off>end) end=off;
    }
    end=(end+1024<size) ? end+1024 : size;
    if (end-first>2097152) goto done;
    text=malloc((size_t)(end-first));
    if (!text || !mesh_read(f,size,first,text,(DWORD)(end-first))) goto done;
    size_t bytes=0;
    for (unsigned i=0;i<n;i++) {
        uint64_t off=mesh_u64(map+2*n+8*mesh_u16(map+2*i));
        char *s=text+(off-first);
        const char *zero=memchr(s,0,(size_t)(end-off<1024 ? end-off : 1024));
        if (!zero || zero==s || !MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,s,(int)(zero-s),NULL,0)) goto done;
        bytes+=(size_t)(zero-s)+1;
    }
    if (bytes>2097152 || !(out=malloc(bytes))) goto done;
    char *cursor=out;
    for (unsigned i=0;i<n;i++) {
        char *s=text+(mesh_u64(map+2*n+8*mesh_u16(map+2*i))-first);
        size_t len=strlen(s)+1;
        memcpy(cursor,s,len);
        cursor+=len;
    }
done:
    free(text);
    free(map);
    return out;
}

static void mesh_stamp(char stamp[96], const BY_HANDLE_FILE_INFORMATION *info, unsigned n)
{
    snprintf(stamp,96,"%lu:%lu:%lu:%lu:%lu:%u",info->nFileIndexHigh,info->nFileIndexLow,
             info->ftLastWriteTime.dwHighDateTime,info->ftLastWriteTime.dwLowDateTime,info->nFileSizeLow,n);
}

/* mesh_names(resource, count, previous_stamp) -> names, stamp | false, stamp (unchanged) | nil */
static int l_mesh_names(lua_State *L)
{
    size_t len=0;
    const char *s=luaL_checklstring(L,1,&len);
    lua_Integer n=luaL_checkinteger(L,2);
    const char *old=lua_tostring(L,3);
    wchar_t path[1024];
    if (n<1 || n>8192 || !mesh_path(active_mesh_format,s,len,path,1024)) return 0;
    HANDLE f=CreateFileW(path,GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_WRITE|FILE_SHARE_DELETE,
                         NULL,OPEN_EXISTING,FILE_ATTRIBUTE_NORMAL,NULL);
    if (f==INVALID_HANDLE_VALUE) return 0;
    BY_HANDLE_FILE_INFORMATION info;
    if (!GetFileInformationByHandle(f,&info) || info.nFileSizeHigh) { CloseHandle(f); return 0; }
    char stamp[96];
    mesh_stamp(stamp,&info,(unsigned)n);
    bool same=old && !strcmp(stamp,old);
    char *names=same ? NULL : mesh_decode(active_mesh_format,f,info.nFileSizeLow,(unsigned)n);
    CloseHandle(f);
    if (same) lua_pushboolean(L,0);
    else {
        if (!names) return 0;
        lua_createtable(L,(int)n,0);
        char *p=names;
        for (int i=1;i<=n;i++) {
            lua_pushstring(L,p);
            lua_rawseti(L,-2,i);
            p+=strlen(p)+1;
        }
        free(names);
    }
    lua_pushstring(L,stamp);
    return 2;
}
#endif
