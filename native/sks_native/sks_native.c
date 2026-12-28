/*
 * ShapeKeySystem_Native.dll: engine reads that are too call-heavy for Lua, starting with the RE4R
 * facial pose read (NativePose.lua). Registers the Lua table `sks_native`; when the DLL or a
 * function is missing, SKS keeps the Lua path.
 *
 * The pose read mirrors NativePose.lua step by step: per animation layer, per motion node, sample
 * each requested joint from the node's animation resource, sum by node weight, then blend the layer
 * over the result of the layers below by its blend mode and rate. Lua computes everything that
 * only changes at bind time (name hashes, mirrored hashes, eyelid / mouth flags, neutral poses)
 * and reads the facial controller's blink / lip-sync layer IDs; this file holds no engine object
 * between calls. Engine methods are found once through the TDB and called through REFramework's
 * invoke wrapper, which takes and returns System.Single as double.
 */
#include <windows.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "API.h"
#include "lua.h"
#include "lauxlib.h"
#include "mesh_names.h"
#include "mesh_blink.h"

#define EXPORT __declspec(dllexport)
#define REQUIRED_LUA "$LuaVersion: Lua 5.4.3 "
#define NATIVE_VERSION 1
#define MAX_SPECS 256
#define MAX_LAYERS 64
#define MAX_MASK 8192
#define MAX_BINDINGS 64

static const REFrameworkPluginFunctions *ref_fn;
static const REFrameworkSDKData *sdk;
static int lua_ok = -1;
static bool names_only;

/* ---------------------------------------------------------------- engine calls */
#pragma pack(push, 1)
typedef struct {
    union {
        uint8_t bytes[128];
        uint8_t byte;
        uint32_t dword;
        uint64_t qword;
        double d;
        void *ptr;
    };
    bool exception_thrown;
} Ret;
#pragma pack(pop)

typedef struct {
    REFrameworkMethodHandle layer_count, layer, generation;
    REFrameworkMethodHandle node_count, node, rate, mode;
    REFrameworkMethodHandle weight, frame, motion_info, motion_name, mirrored;
    REFrameworkMethodHandle info_clear, transform;
    REFrameworkMethodHandle data_clear, valid_position, valid_rotation, position, rotation;
    /* RE4 raw nodes have joint masks. RE9 exposes regular nodes without that API. */
    REFrameworkMethodHandle mask_bits, mask_info, mask_id;
    REFrameworkMethodHandle mask_hash, mask_trans, mask_rot;
    REFrameworkMethodHandle array_length, array_get;
} Methods;
static Methods M;
static bool regular_nodes;
static int methods_state;   /* 0 unresolved, 1 ok, -1 missing */
static char methods_error[160];

static REFrameworkMethodHandle find(const char *type, const char *name)
{
    REFrameworkTDBHandle tdb = sdk->functions->get_tdb();
    REFrameworkMethodHandle m = sdk->tdb->find_method(tdb, type, name);
    if (!m && methods_state == 0)
        snprintf(methods_error, sizeof(methods_error), "missing method %s.%s", type, name);
    return m;
}

static int resolve_methods(void)
{
    if (methods_state) return methods_state;
    Methods m;
    m.layer_count = find("via.motion.Motion", "getLayerCount");
    m.layer = find("via.motion.Motion", "getLayer(System.UInt32)");
    m.generation = find("via.motion.Motion", "get_SkeletonConstructCount");
    m.mask_bits = find("via.motion.Motion", "getJointMaskGroupBits(System.UInt32)");
    m.mask_info = find("via.motion.Motion", "getJointMaskInfo(System.UInt32)");
    m.node_count = find("via.motion.TreeLayer", "getRawMotionNodeCount");
    m.node = find("via.motion.TreeLayer", "getRawMotionNode(System.UInt32)");
    regular_nodes = !m.node_count && !m.node;
    if (regular_nodes) {
        m.node_count = find("via.motion.TreeLayer", "getMotionNodeCount");
        m.node = find("via.motion.TreeLayer", "getMotionNode(System.UInt32)");
    }
    m.rate = find("via.motion.TreeLayer", "get_BlendRate");
    m.mode = find("via.motion.TreeLayer", "get_BlendMode");
    m.mask_id = find("via.motion.TreeLayer", "get_ActiveJointMaskID");
    m.weight = find("via.motion.MotionNodeCtrl", "get_Weight");
    m.frame = find("via.motion.MotionNodeCtrl", "get_Frame");
    m.motion_info = find("via.motion.MotionNodeCtrl", "getMotionInfo(via.motion.MotionInfo)");
    m.motion_name = find("via.motion.MotionNodeCtrl", "get_MotionName");
    m.mirrored = find("via.motion.MotionNodeCtrl", "get_OutputMirrored");
    m.info_clear = find("via.motion.MotionInfo", "clear");
    m.transform = find("via.motion.MotionInfo",
        "getAnimationTransform(System.UInt32, System.Single, via.motion.AnimationTransformData)");
    m.data_clear = find("via.motion.AnimationTransformData", "clear");
    m.valid_position = find("via.motion.AnimationTransformData", "get_ValidPosition");
    m.valid_rotation = find("via.motion.AnimationTransformData", "get_ValidRotation");
    m.position = find("via.motion.AnimationTransformData", "get_Position");
    m.rotation = find("via.motion.AnimationTransformData", "get_Rotation");
    m.mask_hash = find("via.motion.JointMaskInfo", "get_NameHash");
    m.mask_trans = find("via.motion.JointMaskInfo", "get_Trans");
    m.mask_rot = find("via.motion.JointMaskInfo", "get_Rot");
    m.array_length = find("System.Array", "get_Length");
    m.array_get = find("System.Array", "GetValue(System.Int32)");
    REFrameworkMethodHandle *all = (REFrameworkMethodHandle *)&m;
    size_t required = regular_nodes ? offsetof(Methods, mask_bits) : sizeof(m);
    for (size_t i = 0; i < required / sizeof(*all); ++i) {
        if (!all[i]) { methods_state = -1; return methods_state; }
    }
    M = m;
    methods_state = 1;
    return methods_state;
}

/* NativePose.lua's call(): a failed or throwing call is "no value", not an error */
static bool call(REFrameworkMethodHandle m, void *self, void **args, unsigned n, Ret *out)
{
    if (!self) return false;
    memset(out, 0, sizeof(*out));
    REFrameworkResult r = sdk->method->invoke(m, self, args, n * sizeof(void *), out, sizeof(*out));
    return r == REFRAMEWORK_ERROR_NONE && !out->exception_thrown;
}
static bool call0(REFrameworkMethodHandle m, void *self, Ret *out) { return call(m, self, NULL, 0, out); }
static bool call_u32(REFrameworkMethodHandle m, void *self, uint32_t a, Ret *out)
{
    void *args[1] = { (void *)(uintptr_t)a };
    return call(m, self, args, 1, out);
}
static void *single_arg(double v)
{
    uintptr_t slot = 0;
    memcpy(&slot, &v, sizeof(v));
    return (void *)slot;
}
static bool finite(double v) { return v == v && fabs(v) < HUGE_VAL; }
static bool managed(void *p) { return p && sdk->managed_object->is_managed_object(p); }

/* System.String: managed header (0x10), int32 length, UTF-16 data */
static bool string_contains(void *str, const char *needle)
{
    if (!managed(str)) return false;
    int32_t n = *(const int32_t *)((const uint8_t *)str + 0x10);
    const uint16_t *w = (const uint16_t *)((const uint8_t *)str + 0x14);
    size_t m = strlen(needle);
    if (n < 0 || n > 4096 || (size_t)n < m) return false;
    for (int32_t i = 0; i + (int32_t)m <= n; ++i) {
        size_t k = 0;
        while (k < m && w[i + k] == (uint16_t)(unsigned char)needle[k]) ++k;
        if (k == m) return true;
    }
    return false;
}

/* ---------------------------------------------------------------- quaternions (NativePose.lua) */
static void q_normal(double q[4])
{
    double n = sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]);
    if (n < 1e-9) { q[0] = q[1] = q[2] = 0; q[3] = 1; return; }
    for (int k = 0; k < 4; ++k) q[k] /= n;
}
static void q_blend(const double a[4], const double b[4], double t, double out[4])
{
    double sign = a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3] < 0 ? -1 : 1;
    for (int k = 0; k < 4; ++k) out[k] = a[k] * (1 - t) + b[k] * t * sign;
    q_normal(out);
}
static void q_mul(const double a[4], const double b[4], double out[4])
{
    double r[4] = {
        a[3] * b[0] + a[0] * b[3] + a[1] * b[2] - a[2] * b[1],
        a[3] * b[1] - a[0] * b[2] + a[1] * b[3] + a[2] * b[0],
        a[3] * b[2] + a[0] * b[1] - a[1] * b[0] + a[2] * b[3],
        a[3] * b[3] - a[0] * b[0] - a[1] * b[1] - a[2] * b[2] };
    memcpy(out, r, sizeof(r));
    q_normal(out);
}

/* ---------------------------------------------------------------- pose bindings */
enum { FLAG_EYELID = 1, FLAG_MOUTH = 2 };
typedef struct {
    uint32_t hash, mirror_hash;
    int flags;
    double neutral[7];
} Spec;
typedef struct {
    bool valid;
    uintptr_t motion;   /* bindings are shared by rigs with the same joints: the cache is per Motion */
    uint32_t id, bits, generation;
    ULONGLONG due;
    int count;
    uint32_t *hash;
    int8_t *trans, *rot;   /* -1 unknown, 0 false, 1 true */
} Mask;
typedef struct {
    bool used;
    int n;
    Spec spec[MAX_SPECS];
    Mask mask[MAX_LAYERS];
} Binding;
static Binding *bindings[MAX_BINDINGS];

static void mask_free(Mask *m)
{
    free(m->hash); free(m->trans); free(m->rot);
    memset(m, 0, sizeof(*m));
}

/* the layer's joint mask, re-read after 2 s or a new skeleton (NativePose.lua masks()) */
static Mask *layer_mask(Binding *b, void *motion, void *layer, int li, uint32_t generation, bool have_generation)
{
    Mask *m = &b->mask[li];
    ULONGLONG now = GetTickCount64();
    Ret r;
    bool have_id = call0(M.mask_id, layer, &r);
    uint32_t id = r.dword;
    if (m->valid && m->motion == (uintptr_t)motion && have_id == (m->id != UINT32_MAX) && (!have_id || m->id == id)
        && (!have_generation || m->generation == generation) && now < m->due) return m;
    mask_free(m);
    m->valid = true;
    m->motion = (uintptr_t)motion;
    m->id = have_id ? id : UINT32_MAX;
    m->generation = generation;
    m->due = now + 2000;
    if (!have_id || !call_u32(M.mask_bits, motion, id, &r)) return m;
    uint32_t bits = r.dword;
    if (!call_u32(M.mask_info, motion, bits, &r) || !managed(r.ptr)) return m;
    void *arr = r.ptr;
    if (!call0(M.array_length, arr, &r)) return m;
    int32_t n = (int32_t)r.dword;
    if (n < 0 || n > MAX_MASK) return m;
    m->hash = calloc(n ? n : 1, sizeof(uint32_t));
    m->trans = calloc(n ? n : 1, 1);
    m->rot = calloc(n ? n : 1, 1);
    if (!m->hash || !m->trans || !m->rot) {
        mask_free(m);
        m->valid = true; m->motion = (uintptr_t)motion; m->id = id; m->generation = generation; m->due = now + 2000;
        return m;
    }
    for (int32_t i = 0; i < n; ++i) {
        void *args[1] = { (void *)(intptr_t)i };
        if (!call(M.array_get, arr, args, 1, &r) || !r.ptr) continue;
        void *item = r.ptr;
        if (!call0(M.mask_hash, item, &r)) continue;
        int k = m->count++;
        m->hash[k] = r.dword;
        m->trans[k] = call0(M.mask_trans, item, &r) ? (r.byte != 0) : -1;
        m->rot[k] = call0(M.mask_rot, item, &r) ? (r.byte != 0) : -1;
    }
    return m;
}

typedef struct {
    bool has_p, has_q;
    double p[3], q[4];
} Sample;

/* NativePose.lua sample(): one joint of one node's animation resource at a frame */
static bool sample(void *info, void *data, double frame, uint32_t hash, bool mirrored, Sample *s)
{
    Ret r;
    memset(s, 0, sizeof(*s));
    call0(M.data_clear, data, &r);
    void *args[3] = { (void *)(uintptr_t)hash, single_arg(frame), data };
    if (!call(M.transform, info, args, 3, &r) || r.byte == 0) return false;
    if (call0(M.valid_position, data, &r) && r.byte && call0(M.position, data, &r)) {
        float v[3];
        memcpy(v, r.bytes, sizeof(v));
        if (finite(v[0]) && finite(v[1]) && finite(v[2])) {
            s->has_p = true;
            s->p[0] = v[0]; s->p[1] = v[1]; s->p[2] = v[2];
        }
    }
    if (call0(M.valid_rotation, data, &r) && r.byte && call0(M.rotation, data, &r)) {
        float v[4];
        memcpy(v, r.bytes, sizeof(v));
        if (finite(v[0]) && finite(v[1]) && finite(v[2]) && finite(v[3])) {
            double n = sqrt((double)v[0] * v[0] + (double)v[1] * v[1] + (double)v[2] * v[2] + (double)v[3] * v[3]);
            if (n > .5 && n < 1.5) {
                s->has_q = true;
                for (int k = 0; k < 4; ++k) s->q[k] = v[k] / n;
            }
        }
    }
    if (mirrored) {
        if (s->has_p) s->p[0] = -s->p[0];
        if (s->has_q) { s->q[1] = -s->q[1]; s->q[2] = -s->q[2]; }
    }
    return s->has_p || s->has_q;
}

typedef struct { bool exists, has_p, has_q; double p[3], q[4]; } Pose;
typedef struct { bool used; double pw, qw, p[3], q[4]; } Sum;

static double clamp01(double v) { return v < 0 ? 0 : v > 1 ? 1 : v; }

/* NativePose.lua read() for the selected specs; out[i] belongs to spec sel[i] */
static int read_pose(Binding *b, void *motion, void *info, void *data, int blink, int lipsync,
                     const int *sel, int count, Pose *out)
{
    Ret r;
    memset(out, 0, sizeof(Pose) * count);
    if (!call0(M.layer_count, motion, &r)) return 0;
    int nlayer = (int)r.dword;
    if (nlayer < 0 || nlayer > MAX_LAYERS) return 0;
    bool have_generation = call0(M.generation, motion, &r);
    uint32_t generation = r.dword;
    Sum sums[MAX_SPECS];
    for (int li = 0; li < nlayer; ++li) {
        if (!call_u32(M.layer, motion, (uint32_t)li, &r) || !r.ptr) continue;
        void *layer = r.ptr;
        if (!call0(M.node_count, layer, &r)) continue;
        uint32_t nodes = r.dword;
        if (!call0(M.rate, layer, &r)) continue;
        double rate = r.d;
        if (!call0(M.mode, layer, &r)) continue;
        uint32_t mode = r.dword;
        if (nodes > 128 || !finite(rate) || rate <= 0 || (mode != 0 && mode != 1)) continue;
        Mask *mask = regular_nodes ? &b->mask[li] : layer_mask(b, motion, layer, li, generation, have_generation);
        memset(sums, 0, sizeof(Sum) * count);
        for (uint32_t ni = 0; ni < nodes && ni < 32; ++ni) {
            if (!call_u32(M.node, layer, ni, &r) || !r.ptr) continue;
            void *node = r.ptr;
            if (!call0(M.weight, node, &r)) continue;
            double weight = r.d;
            if (!call0(M.frame, node, &r)) continue;
            double frame = r.d;
            if (!finite(weight) || weight <= 1e-6 || !finite(frame)) continue;
            call0(M.info_clear, info, &r);
            void *args[1] = { info };
            if (!call(M.motion_info, node, args, 1, &r) || r.byte == 0) continue;
            bool mirrored = call0(M.mirrored, node, &r) && r.byte != 0;
            int role = 0;   /* 0 other, 1 blink, 2 lip-sync */
            if (!regular_nodes && call0(M.motion_name, node, &r)) {
                if (string_contains(r.ptr, "_blink_")) role = 1;
                else if (string_contains(r.ptr, "_LipSync_")) role = 2;
            }
            /* the controller's layer IDs take precedence over clip-name hints */
            if (li == blink) role = 1; else if (li == lipsync) role = 2;
            for (int i = 0; i < count; ++i) {
                const Spec *spec = &b->spec[sel[i]];
                if (role == 1 && !(spec->flags & FLAG_EYELID)) continue;
                if (role == 2 && !(spec->flags & FLAG_MOUTH)) continue;
                Sample s;
                if (!sample(info, data, frame, mirrored ? spec->mirror_hash : spec->hash, mirrored, &s)) continue;
                for (int k = 0; k < mask->count; ++k) {
                    if (mask->hash[k] != spec->hash) continue;
                    if (mask->trans[k] == 0) s.has_p = false;
                    if (mask->rot[k] == 0) s.has_q = false;
                    break;
                }
                Sum *sum = &sums[i];
                sum->used = true;
                if (s.has_p) {
                    sum->pw += weight;
                    for (int k = 0; k < 3; ++k) sum->p[k] += s.p[k] * weight;
                }
                if (s.has_q) {
                    double dot = sum->q[0] * s.q[0] + sum->q[1] * s.q[1] + sum->q[2] * s.q[2] + sum->q[3] * s.q[3];
                    double sign = sum->qw > 0 && dot < 0 ? -1 : 1;
                    sum->qw += weight;
                    for (int k = 0; k < 4; ++k) sum->q[k] += s.q[k] * weight * sign;
                }
            }
        }
        double alpha = clamp01(rate);
        for (int i = 0; i < count; ++i) {
            Sum *sum = &sums[i];
            if (!sum->used) continue;
            const double *n = b->spec[sel[i]].neutral;
            const double rest_p[3] = { n[0], n[1], n[2] };
            const double rest_q[4] = { n[3], n[4], n[5], n[6] };
            Pose *pose = &out[i];
            pose->exists = true;
            if (sum->pw > 0) {
                const double *base = pose->has_p ? pose->p : rest_p;
                double target[3];
                for (int k = 0; k < 3; ++k) {
                    double v = sum->p[k] / sum->pw;
                    target[k] = mode == 1 ? base[k] + (v - rest_p[k]) * alpha : base[k] * (1 - alpha) + v * alpha;
                }
                memcpy(pose->p, target, sizeof(target));
                pose->has_p = true;
            }
            if (sum->qw > 0) {
                double q[4] = { sum->q[0], sum->q[1], sum->q[2], sum->q[3] };
                q_normal(q);
                double base[4];
                memcpy(base, pose->has_q ? pose->q : rest_q, sizeof(base));
                if (mode == 1) {
                    const double inv[4] = { -rest_q[0], -rest_q[1], -rest_q[2], rest_q[3] };
                    const double identity[4] = { 0, 0, 0, 1 };
                    double delta[4], step[4];
                    q_mul(inv, q, delta);
                    q_blend(identity, delta, alpha, step);
                    q_mul(base, step, pose->q);
                } else {
                    q_blend(base, q, alpha, pose->q);
                }
                pose->has_q = true;
            }
        }
    }
    return 1;
}

/* ---------------------------------------------------------------- blendshape writes */
typedef struct {
    REFrameworkMethodHandle channels, count, list, length, set;
} MeshMethods;
static MeshMethods MM;
static int mesh_state;

static int resolve_mesh_methods(void)
{
    if (mesh_state) return mesh_state;
    REFrameworkTDBHandle tdb = sdk->functions->get_tdb();
    MeshMethods m;
    m.channels = sdk->tdb->find_method(tdb, "via.render.Mesh", "get_BlendShapeChannelNum");
    m.count = sdk->tdb->find_method(tdb, "via.render.Mesh", "get_BlendShapeChannelWeightCount");
    m.list = sdk->tdb->find_method(tdb, "via.render.Mesh", "get_ChannelWeightList");
    m.length = sdk->tdb->find_method(tdb, "System.Array", "get_Length");
    m.set = sdk->tdb->find_method(tdb, "via.render.Mesh", "setBlendShapeChannelWeightParam(System.UInt64, System.Single)");
    mesh_state = m.channels && m.count && m.list && m.length && m.set ? 1 : -1;
    if (mesh_state == 1) MM = m;
    return mesh_state;
}

/* Writer.limit(): the smallest of channel count, weight count and the live weight list (-1 unreadable) */
static int64_t mesh_limit(void *mesh)
{
    Ret r;
    if (!call0(MM.channels, mesh, &r)) return -1;
    int64_t limit = (int32_t)r.dword;
    if (!call0(MM.count, mesh, &r)) return -1;
    int64_t wc = (int32_t)r.dword;
    if (!call0(MM.list, mesh, &r) || !managed(r.ptr)) return -1;
    void *list = r.ptr;
    if (!call0(MM.length, list, &r)) return -1;
    int64_t length = (int32_t)r.dword;
    if (wc < limit) limit = wc;
    if (length < limit) limit = length;
    return limit < 0 ? -1 : limit;
}

/* ---------------------------------------------------------------- scene enumeration */
typedef struct {
    REFrameworkMethodHandle current_scene, find_components, game_object, transform, get_component;
    REFrameworkMethodHandle get_mesh, resource_path, length, get_value;
    void *motion_type, *mesh_type;
} SceneMethods;
static SceneMethods SM;
static int scene_state;

static int resolve_scene_methods(void)
{
    if (scene_state) return scene_state;
    REFrameworkTDBHandle tdb = sdk->functions->get_tdb();
    SceneMethods m;
    m.current_scene = sdk->tdb->find_method(tdb, "via.SceneManager", "get_CurrentScene");
    m.find_components = sdk->tdb->find_method(tdb, "via.Scene", "findComponents(System.Type)");
    m.game_object = sdk->tdb->find_method(tdb, "via.Component", "get_GameObject");
    m.transform = sdk->tdb->find_method(tdb, "via.GameObject", "get_Transform");
    m.get_component = sdk->tdb->find_method(tdb, "via.GameObject", "getComponent(System.Type)");
    m.get_mesh = sdk->tdb->find_method(tdb, "via.render.Mesh", "getMesh");
    m.resource_path = sdk->tdb->find_method(tdb, "via.ResourceHolder", "get_ResourcePath");
    m.length = sdk->tdb->find_method(tdb, "System.Array", "get_Length");
    m.get_value = sdk->tdb->find_method(tdb, "System.Array", "GetValue(System.Int32)");
    REFrameworkTypeDefinitionHandle motion = sdk->tdb->find_type(tdb, "via.motion.Motion");
    REFrameworkTypeDefinitionHandle mesh = sdk->tdb->find_type(tdb, "via.render.Mesh");
    m.motion_type = motion ? sdk->type_definition->get_runtime_type(motion) : NULL;
    m.mesh_type = mesh ? sdk->type_definition->get_runtime_type(mesh) : NULL;
    scene_state = m.current_scene && m.find_components && m.game_object && m.transform && m.get_component
        && m.get_mesh && m.resource_path && m.length && m.get_value && m.motion_type && m.mesh_type ? 1 : -1;
    if (scene_state == 1) SM = m;
    return scene_state;
}

/* a System.String as UTF-8, lower-case ASCII and '/' separators (RE4R Adapter resource_path()) */
static void push_path(lua_State *L, void *str)
{
    luaL_Buffer b;
    luaL_buffinit(L, &b);
    if (managed(str)) {
        int32_t n = *(const int32_t *)((const uint8_t *)str + 0x10);
        const uint16_t *w = (const uint16_t *)((const uint8_t *)str + 0x14);
        if (n > 0 && n <= 1024) {
            for (int32_t i = 0; i < n; ++i) {
                uint32_t c = w[i];
                if (c >= 0xD800 && c <= 0xDBFF && i + 1 < n && w[i + 1] >= 0xDC00 && w[i + 1] <= 0xDFFF) {
                    c = 0x10000 + ((c - 0xD800) << 10) + (w[i + 1] - 0xDC00);
                    ++i;
                }
                if (c == 0x5C) c = '/';   /* backslash */
                if (c >= 'A' && c <= 'Z') c += 32;
                if (c < 0x80) luaL_addchar(&b, (char)c);
                else if (c < 0x800) { luaL_addchar(&b, (char)(0xC0 | (c >> 6))); luaL_addchar(&b, (char)(0x80 | (c & 0x3F))); }
                else if (c < 0x10000) {
                    luaL_addchar(&b, (char)(0xE0 | (c >> 12)));
                    luaL_addchar(&b, (char)(0x80 | ((c >> 6) & 0x3F)));
                    luaL_addchar(&b, (char)(0x80 | (c & 0x3F)));
                } else {
                    luaL_addchar(&b, (char)(0xF0 | (c >> 18)));
                    luaL_addchar(&b, (char)(0x80 | ((c >> 12) & 0x3F)));
                    luaL_addchar(&b, (char)(0x80 | ((c >> 6) & 0x3F)));
                    luaL_addchar(&b, (char)(0x80 | (c & 0x3F)));
                }
            }
        }
    }
    luaL_pushresult(&b);
}

/* ---------------------------------------------------------------- Lua */
static uintptr_t check_address(lua_State *L, int i)
{
    lua_Integer v = luaL_checkinteger(L, i);
    return (uintptr_t)v;
}

/* pose_bind({hash, mirror_hash, flags, n1..n7, ...}) -> id | nil, error */
static int l_pose_bind(lua_State *L)
{
    luaL_checktype(L, 1, LUA_TTABLE);
    lua_Integer len = luaL_len(L, 1);
    if (len <= 0 || len % 10 != 0 || len / 10 > MAX_SPECS) {
        lua_pushnil(L); lua_pushstring(L, "bad spec list"); return 2;
    }
    int slot = -1;
    for (int i = 0; i < MAX_BINDINGS; ++i) if (!bindings[i]) { slot = i; break; }
    if (slot < 0) { lua_pushnil(L); lua_pushstring(L, "too many pose bindings"); return 2; }
    Binding *b = calloc(1, sizeof(Binding));
    if (!b) { lua_pushnil(L); lua_pushstring(L, "out of memory"); return 2; }
    b->n = (int)(len / 10);
    for (int s = 0; s < b->n; ++s) {
        double v[10];
        for (int k = 0; k < 10; ++k) {
            lua_rawgeti(L, 1, s * 10 + k + 1);
            v[k] = lua_tonumber(L, -1);
            lua_pop(L, 1);
        }
        b->spec[s].hash = (uint32_t)(int64_t)v[0];
        b->spec[s].mirror_hash = (uint32_t)(int64_t)v[1];
        b->spec[s].flags = (int)v[2];
        memcpy(b->spec[s].neutral, v + 3, sizeof(double) * 7);
    }
    b->used = true;
    bindings[slot] = b;
    lua_pushinteger(L, slot + 1);
    return 1;
}

static Binding *binding_of(lua_State *L, int i)
{
    lua_Integer id = luaL_checkinteger(L, i);
    if (id < 1 || id > MAX_BINDINGS || !bindings[id - 1]) return NULL;
    return bindings[id - 1];
}

static int l_pose_free(lua_State *L)
{
    lua_Integer id = luaL_checkinteger(L, 1);
    if (id >= 1 && id <= MAX_BINDINGS && bindings[id - 1]) {
        Binding *b = bindings[id - 1];
        for (int li = 0; li < MAX_LAYERS; ++li) mask_free(&b->mask[li]);
        free(b);
        bindings[id - 1] = NULL;
    }
    return 0;
}

/* pose_read(id, motion, info, data, blink_layer, lipsync_layer, {spec index (1-based)...})
   -> {exists, has_p, px, py, pz, has_q, qx, qy, qz, qw, ...} per selected spec | nil, error */
static int l_pose_read(lua_State *L)
{
    Binding *b = binding_of(L, 1);
    if (!b) { lua_pushnil(L); lua_pushstring(L, "unknown pose binding"); return 2; }
    if (resolve_methods() != 1) { lua_pushnil(L); lua_pushstring(L, methods_error); return 2; }
    void *motion = (void *)check_address(L, 2);
    void *info = (void *)check_address(L, 3);
    void *data = (void *)check_address(L, 4);
    int blink = (int)luaL_optinteger(L, 5, -1);
    int lipsync = (int)luaL_optinteger(L, 6, -1);
    luaL_checktype(L, 7, LUA_TTABLE);
    if (!managed(motion) || !managed(info) || !managed(data)) {
        lua_pushnil(L); lua_pushstring(L, "invalid motion or buffers"); return 2;
    }
    int sel[MAX_SPECS], count = 0;
    lua_Integer len = luaL_len(L, 7);
    for (lua_Integer i = 1; i <= len && count < MAX_SPECS; ++i) {
        lua_rawgeti(L, 7, i);
        lua_Integer s = lua_tointeger(L, -1);
        lua_pop(L, 1);
        if (s >= 1 && s <= b->n) sel[count++] = (int)(s - 1);
    }
    Pose out[MAX_SPECS];
    read_pose(b, motion, info, data, blink, lipsync, sel, count, out);
    lua_createtable(L, count * 10, 0);
    int k = 1;
    for (int i = 0; i < count; ++i) {
        const Pose *p = &out[i];
        double row[10] = { p->exists, p->has_p, p->p[0], p->p[1], p->p[2],
                           p->has_q, p->q[0], p->q[1], p->q[2], p->q[3] };
        for (int j = 0; j < 10; ++j) { lua_pushnumber(L, row[j]); lua_rawseti(L, -2, k++); }
    }
    return 1;
}

/* write_weights(mesh, {channel index...}, {weight...}, n) -> writes | nil, error.
   Lua has already decided what to write and which channels may be written; this checks the
   bounds once and writes them in one call. */
static int l_write_weights(lua_State *L)
{
    void *mesh = (void *)check_address(L, 1);
    luaL_checktype(L, 2, LUA_TTABLE);
    luaL_checktype(L, 3, LUA_TTABLE);
    lua_Integer n = luaL_checkinteger(L, 4);
    if (resolve_mesh_methods() != 1) { lua_pushnil(L); lua_pushstring(L, "mesh methods missing"); return 2; }
    if (!managed(mesh)) { lua_pushnil(L); lua_pushstring(L, "invalid mesh"); return 2; }
    int64_t limit = mesh_limit(mesh);
    if (limit < 0) { lua_pushnil(L); lua_pushstring(L, "mesh bounds unreadable"); return 2; }
    int written = 0;
    for (lua_Integer i = 1; i <= n; ++i) {
        lua_rawgeti(L, 2, i);
        lua_Integer idx = lua_tointeger(L, -1);
        lua_rawgeti(L, 3, i);
        double v = lua_tonumber(L, -1);
        lua_pop(L, 2);
        if (idx < 0 || idx >= limit || !finite(v)) continue;
        void *args[2] = { (void *)(uintptr_t)idx, single_arg(v) };
        Ret r;
        if (call(MM.set, mesh, args, 2, &r)) ++written;
    }
    lua_pushinteger(L, written);
    return 1;
}

/* motion_meshes() -> {transform address, mesh resource path, ...} for every via.motion.Motion in
   the current scene whose GameObject has a mesh with a resource | nil, error */
static int l_motion_meshes(lua_State *L)
{
    if (resolve_scene_methods() != 1) { lua_pushnil(L); lua_pushstring(L, "scene methods missing"); return 2; }
    void *manager = sdk->functions->get_native_singleton("via.SceneManager");
    Ret r;
    if (!manager || !call0(SM.current_scene, manager, &r) || !r.ptr) {
        lua_pushnil(L); lua_pushstring(L, "no current scene"); return 2;
    }
    void *scene = r.ptr;
    void *args[1] = { SM.motion_type };
    if (!call(SM.find_components, scene, args, 1, &r) || !managed(r.ptr)) {
        lua_pushnil(L); lua_pushstring(L, "findComponents failed"); return 2;
    }
    void *list = r.ptr;
    if (!call0(SM.length, list, &r)) { lua_pushnil(L); lua_pushstring(L, "component list unreadable"); return 2; }
    int32_t n = (int32_t)r.dword;
    lua_newtable(L);
    int k = 1;
    for (int32_t i = 0; i < n && i < 65536; ++i) {
        void *index[1] = { (void *)(intptr_t)i };
        if (!call(SM.get_value, list, index, 1, &r) || !r.ptr) continue;
        if (!call0(SM.game_object, r.ptr, &r) || !r.ptr) continue;
        void *go = r.ptr;
        if (!call0(SM.transform, go, &r) || !r.ptr) continue;
        void *tr = r.ptr;
        void *type_arg[1] = { SM.mesh_type };
        if (!call(SM.get_component, go, type_arg, 1, &r) || !r.ptr) continue;
        if (!call0(SM.get_mesh, r.ptr, &r) || !r.ptr) continue;
        if (!call0(SM.resource_path, r.ptr, &r) || !r.ptr) continue;
        lua_pushinteger(L, (lua_Integer)(uintptr_t)tr);
        lua_rawseti(L, -2, k++);
        push_path(L, r.ptr);
        lua_rawseti(L, -2, k++);
    }
    return 1;
}

/* motion_joints(name) -> {transform address, ...} for every via.motion.Motion in the current scene
   whose transform has a joint called name (Wilds Adapter's face test, without one Lua call per
   component) | nil, error. name is the address of a System.String that Lua created and keeps
   alive: the plugin never takes or drops a reference to a managed object itself. */
static REFrameworkMethodHandle joint_by_name;
static int l_motion_joints(lua_State *L)
{
    void *str = (void *)check_address(L, 1);
    if (!managed(str)) { lua_pushnil(L); lua_pushstring(L, "invalid name string"); return 2; }
    if (resolve_scene_methods() != 1) { lua_pushnil(L); lua_pushstring(L, "scene methods missing"); return 2; }
    if (!joint_by_name) {
        REFrameworkTDBHandle tdb = sdk->functions->get_tdb();
        joint_by_name = sdk->tdb->find_method(tdb, "via.Transform", "getJointByName(System.String)");
    }
    if (!joint_by_name) { lua_pushnil(L); lua_pushstring(L, "getJointByName missing"); return 2; }
    void *manager = sdk->functions->get_native_singleton("via.SceneManager");
    Ret r;
    if (!manager || !call0(SM.current_scene, manager, &r) || !r.ptr) {
        lua_pushnil(L); lua_pushstring(L, "no current scene"); return 2;
    }
    void *scene = r.ptr;
    void *args[1] = { SM.motion_type };
    if (!call(SM.find_components, scene, args, 1, &r) || !managed(r.ptr)) {
        lua_pushnil(L); lua_pushstring(L, "findComponents failed"); return 2;
    }
    void *list = r.ptr;
    if (!call0(SM.length, list, &r)) { lua_pushnil(L); lua_pushstring(L, "component list unreadable"); return 2; }
    int32_t n = (int32_t)r.dword;
    lua_newtable(L);
    int k = 1;
    for (int32_t i = 0; i < n && i < 65536; ++i) {
        void *index[1] = { (void *)(intptr_t)i };
        if (!call(SM.get_value, list, index, 1, &r) || !r.ptr) continue;
        if (!call0(SM.game_object, r.ptr, &r) || !r.ptr) continue;
        if (!call0(SM.transform, r.ptr, &r) || !r.ptr) continue;
        void *tr = r.ptr;
        void *joint_arg[1] = { str };
        if (!call(joint_by_name, tr, joint_arg, 1, &r) || !r.ptr) continue;
        lua_pushinteger(L, (lua_Integer)(uintptr_t)tr);
        lua_rawseti(L, -2, k++);
    }
    return 1;
}

/* motion_curves(motion, {joint index...}) -> {x | false, ...}: the calculated local position's x of
   each joint (NativeFace.lua reads correction curves as joint translations; a value counts only when
   x, y and z are all finite) | nil, error */
static REFrameworkMethodHandle calculated_position;
static int l_motion_curves(lua_State *L)
{
    void *motion = (void *)check_address(L, 1);
    luaL_checktype(L, 2, LUA_TTABLE);
    if (!calculated_position) {
        REFrameworkTDBHandle tdb = sdk->functions->get_tdb();
        calculated_position = sdk->tdb->find_method(tdb, "via.motion.Motion", "getCalculatedLocalPosition(System.Int32)");
    }
    if (!calculated_position) { lua_pushnil(L); lua_pushstring(L, "getCalculatedLocalPosition missing"); return 2; }
    if (!managed(motion)) { lua_pushnil(L); lua_pushstring(L, "invalid motion"); return 2; }
    lua_Integer n = luaL_len(L, 2);
    lua_createtable(L, (int)n, 0);
    for (lua_Integer i = 1; i <= n; ++i) {
        lua_rawgeti(L, 2, i);
        lua_Integer index = lua_tointeger(L, -1);
        lua_pop(L, 1);
        void *args[1] = { (void *)(intptr_t)(int32_t)index };
        Ret r;
        float v[3];
        if (call(calculated_position, motion, args, 1, &r)) {
            memcpy(v, r.bytes, sizeof(v));
            if (finite(v[0]) && finite(v[1]) && finite(v[2])) { lua_pushnumber(L, v[0]); lua_rawseti(L, -2, i); continue; }
        }
        lua_pushboolean(L, 0);
        lua_rawseti(L, -2, i);
    }
    return 1;
}

/* ---------------------------------------------------------------- per-frame reads */
typedef struct {
    REFrameworkMethodHandle local_position, local_rotation, weight, child, next;
} ReadMethods;
static ReadMethods RM;
static int read_state;

static int resolve_read_methods(void)
{
    if (read_state) return read_state;
    REFrameworkTDBHandle tdb = sdk->functions->get_tdb();
    ReadMethods m;
    m.local_position = sdk->tdb->find_method(tdb, "via.Joint", "get_LocalPosition");
    m.local_rotation = sdk->tdb->find_method(tdb, "via.Joint", "get_LocalRotation");
    m.weight = sdk->tdb->find_method(tdb, "via.render.Mesh", "getBlendShapeChannelWeightParam(System.UInt64)");
    m.child = sdk->tdb->find_method(tdb, "via.Transform", "get_Child");
    m.next = sdk->tdb->find_method(tdb, "via.Transform", "get_Next");
    read_state = m.local_position && m.local_rotation && m.weight && m.child && m.next ? 1 : -1;
    if (read_state == 1) RM = m;
    return read_state;
}

/* joint_poses({joint...}) -> {px, py, pz, qx, qy, qz, qw, ...}; a joint that cannot be read
   gives false in all seven slots (BoneSignals.sampler) | nil, error */
static int l_joint_poses(lua_State *L)
{
    luaL_checktype(L, 1, LUA_TTABLE);
    if (resolve_read_methods() != 1) { lua_pushnil(L); lua_pushstring(L, "joint methods missing"); return 2; }
    lua_Integer n = luaL_len(L, 1);
    lua_createtable(L, (int)(n * 7), 0);
    for (lua_Integer i = 1; i <= n; ++i) {
        lua_rawgeti(L, 1, i);
        void *joint = (void *)(uintptr_t)lua_tointeger(L, -1);
        lua_pop(L, 1);
        float p[3], q[4];
        Ret r;
        bool ok = managed(joint) && call0(RM.local_position, joint, &r);
        if (ok) memcpy(p, r.bytes, sizeof(p));
        ok = ok && call0(RM.local_rotation, joint, &r);
        if (ok) memcpy(q, r.bytes, sizeof(q));
        for (int k = 0; k < 7; ++k) {
            if (ok) lua_pushnumber(L, k < 3 ? p[k] : q[k - 3]); else lua_pushboolean(L, 0);
            lua_rawseti(L, -2, (i - 1) * 7 + k + 1);
        }
    }
    return 1;
}

/* joint_read({joint...}, {mode...}, out?) -> out: 14 slots per joint, local position (3), local
   rotation (4), world position (3), world rotation (4). mode bits: 1 local position, 2 local
   rotation, 4 world position, 8 world rotation; only the requested parts are read, the others and
   any part that cannot be read give false. `out` is reused when given | nil, error */
typedef struct { REFrameworkMethodHandle position, rotation; } PoseMethods;
static PoseMethods PM;
static int pose_state;
static int resolve_pose_methods(void)
{
    if (pose_state) return pose_state;
    REFrameworkTDBHandle tdb = sdk->functions->get_tdb();
    PoseMethods m;
    m.position = sdk->tdb->find_method(tdb, "via.Joint", "get_Position");
    m.rotation = sdk->tdb->find_method(tdb, "via.Joint", "get_Rotation");
    pose_state = m.position && m.rotation ? 1 : -1;
    if (pose_state == 1) PM = m;
    return pose_state;
}

static void push_part(lua_State *L, int out, lua_Integer at, bool ok, const float *v, int n)
{
    for (int k = 0; k < n; ++k) {
        if (ok && finite(v[k])) lua_pushnumber(L, v[k]); else lua_pushboolean(L, 0);
        lua_rawseti(L, out, at + k);
    }
}

static int l_joint_read(lua_State *L)
{
    luaL_checktype(L, 1, LUA_TTABLE);
    luaL_checktype(L, 2, LUA_TTABLE);
    if (resolve_read_methods() != 1 || resolve_pose_methods() != 1) {
        lua_pushnil(L); lua_pushstring(L, "joint methods missing"); return 2;
    }
    lua_Integer n = luaL_len(L, 1);
    if (lua_istable(L, 3)) lua_pushvalue(L, 3); else lua_createtable(L, (int)(n * 14), 0);
    int out = lua_gettop(L);
    REFrameworkMethodHandle getters[4] = { RM.local_position, RM.local_rotation, PM.position, PM.rotation };
    const int sizes[4] = { 3, 4, 3, 4 }, offsets[4] = { 0, 3, 7, 10 };
    for (lua_Integer i = 1; i <= n; ++i) {
        lua_rawgeti(L, 1, i);
        void *joint = (void *)(uintptr_t)lua_tointeger(L, -1);
        lua_pop(L, 1);
        lua_rawgeti(L, 2, i);
        lua_Integer mode = lua_tointeger(L, -1);
        lua_pop(L, 1);
        bool valid = managed(joint);
        for (int part = 0; part < 4; ++part) {
            float v[4] = { 0, 0, 0, 0 };
            bool ok = false;
            if (valid && (mode & (1 << part))) {
                Ret r;
                ok = call0(getters[part], joint, &r);
                if (ok) memcpy(v, r.bytes, sizeof(float) * sizes[part]);
            }
            push_part(L, out, (i - 1) * 14 + offsets[part] + 1, ok, v, sizes[part]);
        }
    }
    return 1;
}

/* joint_positions({joint...}) -> {x, y, z, ...}: local positions only (Wilds reads fcParam joints by
   their z); a joint that cannot be read gives false in its three slots | nil, error */
static int l_joint_positions(lua_State *L)
{
    luaL_checktype(L, 1, LUA_TTABLE);
    if (resolve_read_methods() != 1) { lua_pushnil(L); lua_pushstring(L, "joint methods missing"); return 2; }
    lua_Integer n = luaL_len(L, 1);
    lua_createtable(L, (int)(n * 3), 0);
    for (lua_Integer i = 1; i <= n; ++i) {
        lua_rawgeti(L, 1, i);
        void *joint = (void *)(uintptr_t)lua_tointeger(L, -1);
        lua_pop(L, 1);
        float p[3];
        Ret r;
        bool ok = managed(joint) && call0(RM.local_position, joint, &r);
        if (ok) memcpy(p, r.bytes, sizeof(p));
        for (int k = 0; k < 3; ++k) {
            if (ok) lua_pushnumber(L, p[k]); else lua_pushboolean(L, 0);
            lua_rawseti(L, -2, (i - 1) * 3 + k + 1);
        }
    }
    return 1;
}

/* joint_z({joint...}, {key...}, P, scale) -> true: P[key[i]] = local z of joint[i] * scale, 0 for a
   joint that cannot be read (MH Wilds fcParam joints carry their value in z). No table per call. */
static int l_joint_z(lua_State *L)
{
    luaL_checktype(L, 1, LUA_TTABLE);
    luaL_checktype(L, 2, LUA_TTABLE);
    luaL_checktype(L, 3, LUA_TTABLE);
    lua_Number scale = luaL_checknumber(L, 4);
    if (resolve_read_methods() != 1) { lua_pushnil(L); lua_pushstring(L, "joint methods missing"); return 2; }
    lua_Integer n = luaL_len(L, 1);
    for (lua_Integer i = 1; i <= n; ++i) {
        lua_rawgeti(L, 1, i);
        void *joint = (void *)(uintptr_t)lua_tointeger(L, -1);
        lua_pop(L, 1);
        float p[3];
        Ret r;
        lua_Number v = 0;
        if (managed(joint) && call0(RM.local_position, joint, &r)) { memcpy(p, r.bytes, sizeof(p)); v = p[2] * scale; }
        lua_rawgeti(L, 2, i);
        lua_pushnumber(L, v);
        lua_rawset(L, 3);
    }
    lua_pushboolean(L, 1);
    return 1;
}

/* tap_weights(mesh, {channel index...}) -> {channel count | false, limit | false, weight | false, ...};
   channels at or above the limit are not read | nil, error */
static int l_tap_weights(lua_State *L)
{
    void *mesh = (void *)check_address(L, 1);
    luaL_checktype(L, 2, LUA_TTABLE);
    if (resolve_mesh_methods() != 1 || resolve_read_methods() != 1) {
        lua_pushnil(L); lua_pushstring(L, "mesh methods missing"); return 2;
    }
    if (!managed(mesh)) { lua_pushnil(L); lua_pushstring(L, "invalid mesh"); return 2; }
    lua_Integer n = luaL_len(L, 2);
    lua_createtable(L, (int)n + 2, 0);
    Ret r;
    if (call0(MM.channels, mesh, &r)) lua_pushinteger(L, (int32_t)r.dword); else lua_pushboolean(L, 0);
    lua_rawseti(L, -2, 1);
    int64_t limit = mesh_limit(mesh);
    if (limit >= 0) lua_pushinteger(L, limit); else lua_pushboolean(L, 0);
    lua_rawseti(L, -2, 2);
    for (lua_Integer i = 1; i <= n; ++i) {
        lua_rawgeti(L, 2, i);
        lua_Integer idx = lua_tointeger(L, -1);
        lua_pop(L, 1);
        bool ok = false;
        if (idx >= 0 && idx < limit) {
            void *args[1] = { (void *)(uintptr_t)idx };
            ok = call(RM.weight, mesh, args, 1, &r) && finite(r.d);
        }
        if (ok) lua_pushnumber(L, r.d); else lua_pushboolean(L, 0);
        lua_rawseti(L, -2, i + 2);
    }
    return 1;
}

/* RE9 的部件过滤取决于节点名和网格路径。整棵树的键相同时才沿用 Lua 的过滤结果。
   键只做字节比较，里面的地址不用于取得对象。读取失败时交回 Lua 遍历。 */
static bool append_text(luaL_Buffer *b, void *str)
{
    if (!managed(str)) return false;
    const char *p = (const char *)str + 0x10;
    int32_t n;
    memcpy(&n, p, sizeof(n));
    if (n < 0 || n > 1024) return false;
    luaL_addlstring(b, p, sizeof(n) + n * sizeof(uint16_t));
    return true;
}

static REFrameworkMethodHandle node_name, channel_names;

static bool part_key_walk(luaL_Buffer *b, void *tr, int depth, int *left)
{
    if (--*left < 0) return false;
    Ret r;
    if (!call0(SM.game_object, tr, &r) || !r.ptr) return false;
    void *go = r.ptr;
    if (!call0(node_name, go, &r) || !append_text(b, r.ptr)) return false;
    void *args[] = { SM.mesh_type };
    if (!call(SM.get_component, go, args, 1, &r)) return false;
    void *mesh = r.ptr;
    luaL_addchar(b, (char)depth);
    luaL_addlstring(b, (const char *)&tr, sizeof(tr));
    luaL_addlstring(b, (const char *)&mesh, sizeof(mesh));
    if (mesh) {
        if (!call0(MM.channels, mesh, &r)) return false;
        uint32_t channels = r.dword;
        luaL_addlstring(b, (const char *)&channels, sizeof(channels));
        if (channels) {
            if (!call0(channel_names, mesh, &r) || !r.ptr) return false;
            luaL_addlstring(b, (const char *)&r.ptr, sizeof(r.ptr));
        }
        if (!call0(SM.get_mesh, mesh, &r)) return false;
        luaL_addchar(b, r.ptr != NULL);
        if (r.ptr && (!call0(SM.resource_path, r.ptr, &r) || !append_text(b, r.ptr))) return false;
    }
    if (depth == 8) return true;
    if (!call0(RM.child, tr, &r)) return false;
    for (void *child = r.ptr; child; child = r.ptr) {
        if (!part_key_walk(b, child, depth + 1, left) || !call0(RM.next, child, &r)) return false;
    }
    return true;
}

static int l_part_key(lua_State *L)
{
    void *root = (void *)check_address(L, 1);
    if (!managed(root) || resolve_mesh_methods() != 1 || resolve_scene_methods() != 1 ||
        resolve_read_methods() != 1) return 0;
    REFrameworkTDBHandle tdb = sdk->functions->get_tdb();
    if (!node_name) node_name = sdk->tdb->find_method(tdb, "via.GameObject", "get_Name");
    if (!channel_names) channel_names = sdk->tdb->find_method(tdb, "via.render.Mesh", "get_ChannelNameHash");
    if (!node_name || !channel_names) return 0;
    int left = 256;
    luaL_Buffer b;
    luaL_buffinit(L, &b);
    bool ok = part_key_walk(&b, root, 0, &left);
    luaL_pushresult(&b);
    return ok ? 1 : 0;
}

/* layout_walk(root, head, {anchor, step count, steps..., transform, mesh, ...}, reuse_siblings?) -> true when every
   route still reaches the same transform and mesh (anchor 1 = head, 0 = root) | false | nil, error */
static int l_layout_walk(lua_State *L)
{
    void *root = (void *)check_address(L, 1);
    void *head = (void *)(uintptr_t)luaL_optinteger(L, 2, 0);
    luaL_checktype(L, 3, LUA_TTABLE);
    if (resolve_read_methods() != 1 || resolve_scene_methods() != 1) {
        lua_pushnil(L); lua_pushstring(L, "transform methods missing"); return 2;
    }
    lua_Integer len = luaL_len(L, 3), at = 1;
    /* 同一父节点下的路径按子节点顺序排列。仅在这次调用内复用已经走过的前缀。 */
    bool reuse = lua_toboolean(L, 4);
    void *parent[8] = {0}, *cursor[8] = {0};
    lua_Integer slot[8] = {0};
#define NEXT_VALUE(out) do { lua_rawgeti(L, 3, at++); out = lua_tointeger(L, -1); lua_pop(L, 1); } while (0)
    while (at <= len) {
        lua_Integer anchor, steps, want_transform, want_mesh;
        NEXT_VALUE(anchor);
        NEXT_VALUE(steps);
        void *tr = anchor == 1 ? head : root;
        for (lua_Integer s = 0; s < steps; ++s) {
            lua_Integer index;
            NEXT_VALUE(index);
            Ret r;
            void *base = tr;
            lua_Integer k = 0;
            if (reuse && s < 8 && tr && parent[s] == tr && slot[s] <= index) {
                tr = cursor[s];
                k = slot[s];
            } else {
                tr = call0(RM.child, tr, &r) ? r.ptr : NULL;
            }
            for (; tr && k < index; ++k) tr = call0(RM.next, tr, &r) ? r.ptr : NULL;
            if (s < 8) { parent[s] = base; slot[s] = index; cursor[s] = tr; }
        }
        NEXT_VALUE(want_transform);
        NEXT_VALUE(want_mesh);
        Ret r;
        if (!tr || (lua_Integer)(uintptr_t)tr != want_transform) { lua_pushboolean(L, 0); return 1; }
        if (!call0(SM.game_object, tr, &r) || !r.ptr) { lua_pushboolean(L, 0); return 1; }
        void *type_arg[1] = { SM.mesh_type };
        if (!call(SM.get_component, r.ptr, type_arg, 1, &r) || (lua_Integer)(uintptr_t)r.ptr != want_mesh) {
            lua_pushboolean(L, 0); return 1;
        }
    }
#undef NEXT_VALUE
    lua_pushboolean(L, 1);
    return 1;
}

/* child_key(transform, recursive) -> "addr,addr,..." | nil, error
   recursive false: the direct children in order. true: the transform and all its descendants,
   depth first (the order of a Lua walk over get_Child / get_Next). At most 4096 nodes. */
#define CHILD_KEY_MAX 4096
static void child_key_walk(luaL_Buffer *b, void *tr, int recursive, int depth, int *count)
{
    Ret r;
    if (recursive) {
        char num[24];
        snprintf(num, sizeof(num), "%lld,", (long long)(uintptr_t)tr);
        luaL_addstring(b, num);
        ++*count;
        if (depth > 32) return;
    }
    void *child = call0(RM.child, tr, &r) ? r.ptr : NULL;
    while (child && *count < CHILD_KEY_MAX) {
        if (recursive) child_key_walk(b, child, 1, depth + 1, count);
        else {
            char num[24];
            snprintf(num, sizeof(num), "%lld,", (long long)(uintptr_t)child);
            luaL_addstring(b, num);
            ++*count;
        }
        child = call0(RM.next, child, &r) ? r.ptr : NULL;
    }
}

static int l_child_key(lua_State *L)
{
    void *root = (void *)check_address(L, 1);
    int recursive = lua_toboolean(L, 2);
    if (resolve_read_methods() != 1) { lua_pushnil(L); lua_pushstring(L, "transform methods missing"); return 2; }
    if (!managed(root)) { lua_pushnil(L); lua_pushstring(L, "not a managed object"); return 2; }
    luaL_Buffer b;
    luaL_buffinit(L, &b);
    int count = 0;
    child_key_walk(&b, root, recursive, 0, &count);
    luaL_pushresult(&b);
    return 1;
}

static int l_version(lua_State *L) { lua_pushinteger(L, NATIVE_VERSION); return 1; }

/* now() -> seconds from QueryPerformanceCounter, for the per-stage timings (os.clock counts whole
   milliseconds on Windows) */
static int l_now(lua_State *L)
{
    static double inv_freq = 0;
    LARGE_INTEGER t;
    if (inv_freq == 0) {
        LARGE_INTEGER f;
        QueryPerformanceFrequency(&f);
        inv_freq = 1.0 / (double)f.QuadPart;
    }
    QueryPerformanceCounter(&t);
    lua_pushnumber(L, (double)t.QuadPart * inv_freq);
    return 1;
}

static void sks_register(lua_State *L)
{
    if (names_only) {
        lua_newtable(L);
        lua_pushcfunction(L, l_mesh_names);
        lua_setfield(L, -2, !strcmp(active_mesh_format->game, "MHRISE") ? "rise_names" : "mesh_names");
        if (active_mesh_format->blend>=64) {
            lua_pushcfunction(L, l_blink_fit);
            lua_setfield(L, -2, "blink_fit");
        }
        lua_setglobal(L, "sks_native");
        return;
    }
    static const luaL_Reg fns[] = { { "version", l_version }, { "pose_bind", l_pose_bind },
        { "pose_free", l_pose_free }, { "pose_read", l_pose_read }, { "write_weights", l_write_weights },
        { "motion_meshes", l_motion_meshes }, { "motion_joints", l_motion_joints }, { "motion_curves", l_motion_curves },
        { "joint_poses", l_joint_poses }, { "joint_positions", l_joint_positions }, { "tap_weights", l_tap_weights }, { "layout_walk", l_layout_walk },
        { "part_key", l_part_key },
        { "now", l_now }, { "joint_read", l_joint_read }, { "child_key", l_child_key }, { "joint_z", l_joint_z },
        { NULL, NULL } };
    lua_newtable(L);
    luaL_setfuncs(L, fns, 0);
    if (active_mesh_format && strcmp(active_mesh_format->game,"MHWILDS")) {
        lua_pushcfunction(L, l_mesh_names);
        lua_setfield(L, -2, "mesh_names");
    }
    if (active_mesh_format) {
        lua_pushcfunction(L, l_blink_fit);
        lua_setfield(L, -2, "blink_fit");
    }
    lua_setglobal(L, "sks_native");
}

/* ---------------------------------------------------------------- REFramework */
static int host_lua_matches(void *module)
{
    const unsigned char *base = (const unsigned char *)module;
    if (!base) return 0;
    const IMAGE_DOS_HEADER *dos = (const IMAGE_DOS_HEADER *)base;
    const IMAGE_NT_HEADERS *nt = (const IMAGE_NT_HEADERS *)(base + dos->e_lfanew);
    const unsigned char *end = base + nt->OptionalHeader.SizeOfImage;
    const size_t m = sizeof(REQUIRED_LUA) - 1;
    for (const unsigned char *p = base; p < end;) {
        MEMORY_BASIC_INFORMATION mi;
        if (!VirtualQuery(p, &mi, sizeof(mi))) break;
        const unsigned char *r_end = (const unsigned char *)mi.BaseAddress + mi.RegionSize;
        if (r_end > end) r_end = end;
        DWORD prot = mi.Protect & 0xff;
        int readable = mi.State == MEM_COMMIT && !(mi.Protect & PAGE_GUARD) &&
            (prot == PAGE_READONLY || prot == PAGE_READWRITE || prot == PAGE_EXECUTE_READ ||
             prot == PAGE_EXECUTE_READWRITE || prot == PAGE_WRITECOPY || prot == PAGE_EXECUTE_WRITECOPY);
        if (readable && (size_t)(r_end - p) >= m) {
            for (const unsigned char *q = p; q + m <= r_end; ++q) {
                if (*q == '$' && !memcmp(q, REQUIRED_LUA, m)) return 1;
            }
        }
        p = r_end;
    }
    return 0;
}

static void on_lua_created(lua_State *L)
{
    if (lua_ok == 0) return;
    sks_register(L);
}

static void on_lua_destroyed(lua_State *L)
{
    (void)L;
    for (int i = 0; i < MAX_BINDINGS; ++i) {
        if (!bindings[i]) continue;
        for (int li = 0; li < MAX_LAYERS; ++li) mask_free(&bindings[i]->mask[li]);
        free(bindings[i]);
        bindings[i] = NULL;
    }
}

EXPORT void reframework_plugin_required_version(REFrameworkPluginVersion *v)
{
    v->major = REFRAMEWORK_PLUGIN_VERSION_MAJOR;
    v->minor = 0;
    v->patch = 0;
}

EXPORT bool reframework_plugin_initialize(const REFrameworkPluginInitializeParam *param)
{
    ref_fn = param->functions;
    sdk = param->sdk;
    const char *game = param->version ? param->version->game_name : NULL;
    if (!sdk || !game) return true;
    active_mesh_format = mesh_format(game);
    if (!active_mesh_format && strcmp(game, "MHWILDS") != 0) return true;
    names_only = !_stricmp(game, "MHRISE") || !_stricmp(game, "ONIMUSHA_WOTS");
    lua_ok = host_lua_matches(param->reframework_module);
    if (!lua_ok) {
        ref_fn->log_error("[ShapeKeySystem_Native] REFramework does not use Lua 5.4.3: not registering sks_native");
        return true;
    }
    ref_fn->on_lua_state_created(on_lua_created);
    ref_fn->on_lua_state_destroyed(on_lua_destroyed);
    ref_fn->log_info("[ShapeKeySystem_Native] sks_native ready");
    return true;
}
