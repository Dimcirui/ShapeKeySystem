/* Rise loose armor meshes only. Reads the pre-SF6 header, blend remap and a bounded string span.
   No vertex data, file handles or engine pointers are retained. All offsets are little endian. */
#ifndef SKS_RISE_NAMES_H
#define SKS_RISE_NAMES_H
#include <windows.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>
#include "lua.h"
#include "lauxlib.h"

static uint16_t rise_u16(const void *p) { uint16_t v; memcpy(&v,p,2); return v; }
static uint32_t rise_u32(const void *p) { uint32_t v; memcpy(&v,p,4); return v; }
static uint64_t rise_u64(const void *p) { uint64_t v; memcpy(&v,p,8); return v; }

static bool rise_path(const char *s, size_t len, wchar_t *path, size_t cap)
{
    if (len < 17 || len > 384 || memcmp(s,"player/mod/",11) || memcmp(s+len-5,".mesh",5))
        return false;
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
    int written = swprintf(file,available,L"natives\\STM\\%hs.2109148288",s);
    if (written<=0 || (size_t)written>=available) return false;
    for (; *file; ++file) if (*file==L'/') *file=L'\\';
    return true;
}

static bool rise_read(HANDLE f, uint64_t size, uint64_t off, void *p, DWORD len)
{
    LARGE_INTEGER pos;
    DWORD got=0;
    if (off>size || len>size-off) return false;
    pos.QuadPart=(LONGLONG)off;
    return SetFilePointerEx(f,pos,NULL,FILE_BEGIN) && ReadFile(f,p,len,&got,NULL) && got==len;
}

/* Returns a compact sequence of NUL-terminated UTF-8 strings in channel order. */
static char *rise_decode(HANDLE f, uint64_t size, unsigned n)
{
    unsigned char header[128], materials, bone_count[4]={0};
    if (!n || n>8192 || size>UINT32_MAX || !rise_read(f,size,0,header,sizeof header)) return NULL;
    uint32_t version=rise_u32(header+4);
    if (memcmp(header,"MESH",4) || (version!=21091000 && version!=21041600) || rise_u32(header+8)!=size) return NULL;
    unsigned total=rise_u16(header+18);
    uint64_t lod=rise_u64(header+24), bones=rise_u64(header+48), blend=rise_u64(header+64);
    uint64_t remap=rise_u64(header+112), strings=rise_u64(header+120);
    if (lod<128 || lod>=size || blend<128 || blend>=size || remap<128 || strings<128 ||
        !rise_read(f,size,lod+1,&materials,1) ||
        (bones && (bones<128 || !rise_read(f,size,bones,bone_count,4))) ||
        total<n+materials || total-n-materials!=rise_u32(bone_count)) return NULL;

    unsigned char *map=malloc(2*n+8*total);
    char *text=NULL, *out=NULL;
    if (!map || !rise_read(f,size,remap,map,2*n) || !rise_read(f,size,strings,map+2*n,8*total)) goto done;
    uint64_t first=size, end=0;
    for (unsigned i=0;i<n;i++) {
        unsigned id=rise_u16(map+i*2);
        if (id>=total) goto done;
        uint64_t off=rise_u64(map+2*n+8*id);
        if (off<strings+8*total || off>=size) goto done;
        if (off<first) first=off;
        if (off>end) end=off;
    }
    end=(end+1024<size) ? end+1024 : size;
    if (end-first>2097152) goto done;
    text=malloc((size_t)(end-first));
    if (!text || !rise_read(f,size,first,text,(DWORD)(end-first))) goto done;
    size_t bytes=0;
    for (unsigned i=0;i<n;i++) {
        uint64_t off=rise_u64(map+2*n+8*rise_u16(map+2*i));
        char *s=text+(off-first);
        const char *zero=memchr(s,0,(size_t)(end-off<1024 ? end-off : 1024));
        if (!zero || zero==s || !MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,s,(int)(zero-s),NULL,0)) goto done;
        bytes+=(size_t)(zero-s)+1;
    }
    if (bytes>2097152 || !(out=malloc(bytes))) goto done;
    char *cursor=out;
    for (unsigned i=0;i<n;i++) {
        char *s=text+(rise_u64(map+2*n+8*rise_u16(map+2*i))-first);
        size_t len=strlen(s)+1;
        memcpy(cursor,s,len);
        cursor+=len;
    }
done:
    free(text);
    free(map);
    return out;
}

/* rise_names(resource, count, previous_stamp) -> names, stamp | false, stamp (unchanged) | nil */
static int l_rise_names(lua_State *L)
{
    size_t len=0;
    const char *s=luaL_checklstring(L,1,&len);
    lua_Integer n=luaL_checkinteger(L,2);
    const char *old=lua_tostring(L,3);
    wchar_t path[1024];
    if (n<1 || n>8192 || !rise_path(s,len,path,1024)) return 0;
    HANDLE f=CreateFileW(path,GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_WRITE|FILE_SHARE_DELETE,
                         NULL,OPEN_EXISTING,FILE_ATTRIBUTE_NORMAL,NULL);
    if (f==INVALID_HANDLE_VALUE) return 0;
    BY_HANDLE_FILE_INFORMATION info;
    if (!GetFileInformationByHandle(f,&info) || info.nFileSizeHigh) { CloseHandle(f); return 0; }
    char stamp[96];
    snprintf(stamp,sizeof stamp,"%lu:%lu:%lu:%lu:%lu:%u",info.nFileIndexHigh,info.nFileIndexLow,
             info.ftLastWriteTime.dwHighDateTime,info.ftLastWriteTime.dwLowDateTime,info.nFileSizeLow,(unsigned)n);
    bool same=old && !strcmp(stamp,old);
    char *names=same ? NULL : rise_decode(f,info.nFileSizeLow,(unsigned)n);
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
