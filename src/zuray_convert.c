#include "zuray_convert.h"

#include <limits.h>
#include <math.h>
#include <string.h>

#include "lang/internal.h"
#include "mem/heap.h"
#include "table/domain.h"
#include "table/sym.h"

/* The engine counts from 2000-01-01, R from 1970-01-01. */
#define EPOCH_DAYS 10957
#define EPOCH_SECS INT64_C(946684800)
#define NS_PER_SEC INT64_C(1000000000)
#define NS_PER_MS INT64_C(1000000)

/* Rows between two looks for an interrupt. */
#define CHUNK 65536

/* ---- seconds and nanoseconds -------------------------------------------- */

/* `s` seconds and `ns` nanoseconds (0 to 10^9) as a double. One division rounds
 * once. Past 2^53 ns the two are added, which still gives back the double that
 * to_ns() was given: there, doubles are more than a nanosecond apart. */
static double to_secs(int64_t s, int64_t ns)
{
    if (s > -9007199 && s < 9007199) return (double)(s * NS_PER_SEC + ns) / 1e9;
    return (double)s + (double)ns / 1e9;
}

/* Nanoseconds since 2000 (or since zero) as seconds since `epoch`. */
static double from_ns(int64_t ns, int64_t epoch)
{
    int64_t s = ns / NS_PER_SEC, part = ns % NS_PER_SEC;
    if (part < 0) { part += NS_PER_SEC; s--; }
    return to_secs(s + epoch, part);
}

/* ---- one value, R to engine --------------------------------------------- */

/* Seconds since `epoch` as nanoseconds since 2000 (or since zero), to the
 * nearest. The whole and the broken part go separately, because one double
 * cannot hold a time of today to the nanosecond. 0 when out of range; the lowest
 * int64_t is null.
 *
 * Doubles are 238 ns apart today. So one that means 12:34:56.123456 is really
 * 1 ns more, and would not match that time from a file. Where a whole number of
 * microseconds is the same double, that is the time meant. */
static int to_ns(double secs, int64_t epoch, int64_t *ns)
{
    double whole = floor(secs);
    if (!(whole >= -1e11 && whole <= 1e11)) return 0;
    int64_t part = (int64_t)llround((secs - whole) * 1e9);
    int64_t us = (part + 500) / 1000 * 1000;
    if (us != part && to_secs((int64_t)whole, us) == secs) part = us;
    int64_t s = (int64_t)whole - epoch;
    /* The range begins inside this second, `skip` ns after its start. */
    const int64_t first = INT64_MIN / NS_PER_SEC - 1;
    const int64_t skip = NS_PER_SEC + INT64_MIN % NS_PER_SEC;
    if (s == first) {
        if (part <= skip) return 0;
        *ns = INT64_MIN + (part - skip);
        return 1;
    }
    return !__builtin_mul_overflow(s, NS_PER_SEC, ns) && !__builtin_add_overflow(*ns, part, ns);
}

static zuray_reason to_date(double days, int32_t *out)
{
    if (days != floor(days)) return ZURAY_FRACTION;
    double d = days - EPOCH_DAYS;
    if (!(d > INT32_MIN && d <= INT32_MAX)) return ZURAY_RANGE;
    *out = (int32_t)d;
    return ZURAY_OK;
}

/* Milliseconds, when the value is a whole number of them to the nanosecond:
 * 0.1 + 0.2 is 300 ms, although no double is. */
static zuray_reason to_time(double secs, int32_t *out)
{
    int64_t ns;
    if (!to_ns(secs, 0, &ns)) return ZURAY_RANGE;
    if (ns % NS_PER_MS) return ZURAY_FRACTION;
    int64_t ms = ns / NS_PER_MS;
    if (ms <= INT32_MIN || ms > INT32_MAX) return ZURAY_RANGE;
    *out = (int32_t)ms;
    return ZURAY_OK;
}

/* Convert `n` rows into `out`, cells of the engine's type, and stop at the
 * first that does not fit. Returns its place, or -1. `*nulls` is set when one
 * is written, and else left alone. */
static int64_t convert(const zuray_source *src, int64_t from, int64_t n, void *out,
                       int *nulls, zuray_reason *why)
{
    const int *in_int = (const int *)src->data + from;
    const double *in_dbl = (const double *)src->data + from;
    *why = ZURAY_OK;

    switch (src->kind) {
    case ZURAY_LOGICAL:
        for (int64_t i = 0; i < n; i++) {
            if (in_int[i] == INT_MIN) { *why = ZURAY_NA; return i; }
            ((uint8_t *)out)[i] = in_int[i] != 0;
        }
        return -1;
    case ZURAY_INTEGER: { /* INT_MIN is R's NA and the engine's null */
        int na = 0;
        for (int64_t i = 0; i < n; i++) na |= in_int[i] == INT_MIN;
        memcpy(out, in_int, (size_t)n * sizeof *in_int);
        if (na) *nulls = 1;
        return -1;
    }
    case ZURAY_INTEGER64: { /* likewise INT64_MIN, for zuint and bit64 */
        const int64_t *in = (const int64_t *)src->data + from;
        int na = 0;
        for (int64_t i = 0; i < n; i++) na |= in[i] == INT64_MIN;
        memcpy(out, in, (size_t)n * sizeof *in);
        if (na) *nulls = 1;
        return -1;
    }
    default: break;
    }

    int8_t type = zuray_engine_type(src->kind);
    for (int64_t i = 0; i < n; i++) {
        double x = !src->is_int ? in_dbl[i] : in_int[i] == INT_MIN ? NULL_F64 : (double)in_int[i];
        if (isinf(x)) {
            if (!src->lossy) { *why = ZURAY_INFINITE; return i; }
            x = NAN;
        }
        int null = isnan(x);
        *nulls |= null;
        switch (type) {
        case RAY_F64:
            ((double *)out)[i] = null ? NULL_F64 : x; /* one NaN for all of R's */
            break;
        case RAY_DATE:
            if (null) ((int32_t *)out)[i] = NULL_I32;
            else *why = to_date(x, (int32_t *)out + i);
            break;
        case RAY_TIME:
            if (null) ((int32_t *)out)[i] = NULL_I32;
            else *why = to_time(x * src->scale, (int32_t *)out + i);
            break;
        default: /* TIMESTAMP and TIMESPAN */
            if (null) ((int64_t *)out)[i] = NULL_I64;
            else if (!to_ns(x * src->scale, type == RAY_TIMESTAMP ? EPOCH_SECS : 0,
                            (int64_t *)out + i)) *why = ZURAY_RANGE;
        }
        if (*why) return i;
    }
    return -1;
}

/* ---- columns, R to engine ----------------------------------------------- */

int8_t zuray_engine_type(zuray_kind kind)
{
    static const int8_t types[] = {
        [ZURAY_LOGICAL] = RAY_BOOL, [ZURAY_INTEGER] = RAY_I32, [ZURAY_DOUBLE] = RAY_F64,
        [ZURAY_INTEGER64] = RAY_I64, [ZURAY_DATE] = RAY_DATE, [ZURAY_DATETIME] = RAY_TIMESTAMP,
        [ZURAY_DURATION] = RAY_TIMESPAN, [ZURAY_TIME] = RAY_TIME, [ZURAY_SYMBOL] = RAY_SYM,
        [ZURAY_STRING] = RAY_STR};
    return types[kind];
}

int64_t zuray_check(const zuray_source *src, int64_t from, int64_t n, zuray_reason *why)
{
    int64_t cells[512]; /* as wide as the widest type */
    int nulls = 0;
    *why = ZURAY_OK;
    if (src->kind == ZURAY_INTEGER || src->kind == ZURAY_INTEGER64) return -1; /* all fit */
    for (int64_t done = 0; done < n;) {
        int64_t m = n - done < 512 ? n - done : 512;
        int64_t bad = convert(src, from + done, m, cells, &nulls, why);
        if (bad >= 0) return from + done + bad;
        done += m;
    }
    return -1;
}

ray_t *zuray_new_vector(zuray_kind kind, int64_t n)
{
    /* A symbol's number is below 2^31, so 32 bits hold every one. */
    ray_t *v = kind == ZURAY_SYMBOL ? ray_sym_vec_new(RAY_SYM_W32, n)
                                    : ray_vec_new(zuray_engine_type(kind), n);
    return v ? v : ray_error("oom", NULL);
}

/* Between two pieces of work: NULL, or the error to stop with. */
static ray_t *pause_work(int64_t done, int64_t total)
{
    ray_progress_update("copy", NULL, (uint64_t)done, (uint64_t)total);
    return ray_interrupted() ? ray_error("cancel", "interrupted") : NULL;
}

ray_t *zuray_fill_vector(ray_t *v, const zuray_source *src, int64_t n)
{
    int size = ray_elem_size(v->type), nulls = 0;
    for (int64_t done = 0; done < n;) {
        int64_t m = n - done < CHUNK ? n - done : CHUNK;
        zuray_reason why;
        if (convert(src, done, m, (char *)ray_data(v) + v->len * size, &nulls, &why) >= 0)
            return ray_error("domain", "a value changed while it was copied");
        v->len += m;
        done += m;
        if (nulls) v->attrs |= RAY_ATTR_HAS_NULLS;
        ray_t *stop = pause_work(done, n);
        if (stop) return stop;
    }
    return NULL;
}

size_t zuray_cache_slot(const void *key)
{
    /* Fibonacci hashing: the low bits of an address are all alike. */
    return (size_t)(((uint64_t)(uintptr_t)key * UINT64_C(11400714819323198485)) >> 52) &
           (ZURAY_CACHE - 1);
}

ray_t *zuray_fill_text(ray_t **v, const zuray_text_in *text, int64_t n, zuray_cache *cache)
{
    if ((*v)->type == RAY_STR) {
        for (int64_t i = 0; i < n; i++) {
            ray_t *longer = ray_str_vec_append(*v, text[i].s ? text[i].s : "",
                                               text[i].s ? text[i].len : 0);
            if (!longer) return ray_error("oom", NULL);
            if (RAY_IS_ERR(longer)) return longer; /* and `*v` is as it was */
            *v = longer;
        }
        return pause_work((*v)->len, (*v)->len);
    }
    uint32_t *out = (uint32_t *)ray_data(*v) + (*v)->len;
    int nulls = 0;
    for (int64_t i = 0; i < n; i++) {
        int64_t id = 0; /* the null symbol, which is also "" */
        if (text[i].s && text[i].len) {
            size_t at = zuray_cache_slot(text[i].s);
            if (text[i].lasting && cache->slot[at].key == text[i].s)
                id = cache->slot[at].id;
            else {
                /* A value, not a name: a dot in it does not split it. */
                id = ray_sym_intern_no_split_unlocked(text[i].s, text[i].len);
                if (id < 0) return ray_error("oom", NULL);
                if (text[i].lasting) {
                    cache->slot[at].key = text[i].s;
                    cache->slot[at].id = id;
                }
            }
        }
        nulls |= id == 0;
        out[i] = (uint32_t)id;
    }
    (*v)->len += n;
    if (nulls) (*v)->attrs |= RAY_ATTR_HAS_NULLS;
    return pause_work((*v)->len, (*v)->len);
}

ray_t *zuray_first(ray_t *v, int *made)
{
    ray_t *x = collection_elem(v, 0, made);
    return x ? x : ray_error("oom", NULL);
}

int zuray_is_utf8(const char *s, size_t n)
{
    const unsigned char *p = (const unsigned char *)s, *end = p + n;
    while (p < end) {
        unsigned c = *p++;
        if (c < 0x80) continue;
        int more = c >= 0xc2 && c <= 0xdf ? 1 : (c & 0xf0) == 0xe0 ? 2 : c >= 0xf0 && c <= 0xf4 ? 3 : 0;
        if (!more || end - p < more) return 0;
        /* No longer form than needed, no surrogate, nothing past U+10FFFF. */
        unsigned low = c == 0xe0 ? 0xa0 : c == 0xf0 ? 0x90 : 0x80;
        unsigned high = c == 0xed ? 0x9f : c == 0xf4 ? 0x8f : 0xbf;
        if (*p < low || *p > high) return 0;
        for (int i = 1; i < more; i++)
            if ((p[i] & 0xc0) != 0x80) return 0;
        p += more;
    }
    return 1;
}

/* ---- engine to R -------------------------------------------------------- */

int zuray_view_of(ray_t *v, zuray_view *w)
{
    memset(w, 0, sizeof *w);
    if (!v || RAY_IS_ERR(v) || RAY_IS_NULL(v)) return 0;
    w->obj = v;
    w->is_atom = v->type < 0;
    w->type = (int8_t)(w->is_atom ? -v->type : v->type);
    switch (w->type) {
    case RAY_BOOL: case RAY_U8: case RAY_I16: case RAY_I32: case RAY_I64: case RAY_F32:
    case RAY_F64: case RAY_DATE: case RAY_TIME: case RAY_TIMESTAMP: case RAY_TIMESPAN:
    case RAY_GUID: case RAY_SYM: case RAY_STR: break;
    default: return 0;
    }
    if (!w->is_atom) {
        w->n = v->len;
        w->data = ray_data(v);
        return 1;
    }
    w->n = 1;
    w->is_null = RAY_ATOM_IS_NULL(v);
    w->data = &w->cell;
    if (w->is_null) return 1;
    switch (w->type) {
    case RAY_BOOL: w->cell.b[0] = v->b8 != 0; break;
    case RAY_U8: w->cell.b[0] = v->u8; break;
    case RAY_I16: w->cell.i16 = v->i16; break;
    case RAY_I32: w->cell.i32 = v->i32; break;
    /* An atom keeps these two in 64 bits. */
    case RAY_DATE: case RAY_TIME: w->cell.i32 = (int32_t)v->i64; break;
    case RAY_F32: case RAY_F64: w->cell.f64 = v->f64; break; /* F32 too is held as a double */
    case RAY_GUID:
        if (v->obj) memcpy(w->cell.b, ray_data(v->obj), 16);
        break;
    default: w->cell.i64 = v->i64;
    }
    return 1;
}

zuray_r_storage zuray_storage(int8_t type)
{
    switch (type) {
    case RAY_BOOL: return ZURAY_AS_LOGICAL;
    case RAY_U8: case RAY_I16: case RAY_I32: return ZURAY_AS_INT;
    case RAY_I64: return ZURAY_AS_INT64;
    case RAY_SYM: case RAY_STR: case RAY_GUID: return ZURAY_AS_TEXT;
    default: return ZURAY_AS_DOUBLE;
    }
}

static void read_int(const zuray_view *w, int64_t from, int64_t n, int *out, int na)
{
    if (w->is_null) { for (int64_t i = 0; i < n; i++) out[i] = na; return; }
    switch (w->type) {
    case RAY_BOOL:
        for (int64_t i = 0; i < n; i++) out[i] = ((const uint8_t *)w->data)[from + i] != 0;
        break;
    case RAY_U8: /* has no null */
        for (int64_t i = 0; i < n; i++) out[i] = ((const uint8_t *)w->data)[from + i];
        break;
    case RAY_I16:
        for (int64_t i = 0; i < n; i++) {
            int16_t x = ((const int16_t *)w->data)[from + i];
            out[i] = x == NULL_I16 ? na : x;
        }
        break;
    default:
        for (int64_t i = 0; i < n; i++) {
            int32_t x = ((const int32_t *)w->data)[from + i];
            out[i] = x == NULL_I32 ? na : x;
        }
    }
}

static void read_double(const zuray_view *w, int64_t from, int64_t n, double *out, double na)
{
    if (w->is_null) { for (int64_t i = 0; i < n; i++) out[i] = na; return; }
    int64_t epoch = w->type == RAY_TIMESTAMP ? EPOCH_SECS : 0;
    switch (w->type) {
    case RAY_F32:
        if (!w->is_atom) {
            for (int64_t i = 0; i < n; i++) {
                float x = ((const float *)w->data)[from + i];
                out[i] = isnan(x) ? na : x;
            }
            break;
        }
        /* fall through: a single one is held as a double */
    case RAY_F64:
        for (int64_t i = 0; i < n; i++) {
            double x = ((const double *)w->data)[from + i];
            out[i] = isnan(x) ? na : x;
        }
        break;
    case RAY_DATE:
        for (int64_t i = 0; i < n; i++) {
            int32_t x = ((const int32_t *)w->data)[from + i];
            out[i] = x == NULL_I32 ? na : (double)x + EPOCH_DAYS;
        }
        break;
    case RAY_TIME:
        for (int64_t i = 0; i < n; i++) {
            int32_t x = ((const int32_t *)w->data)[from + i];
            out[i] = x == NULL_I32 ? na : x / 1e3;
        }
        break;
    default:
        for (int64_t i = 0; i < n; i++) {
            int64_t x = ((const int64_t *)w->data)[from + i];
            out[i] = x == NULL_I64 ? na : from_ns(x, epoch);
        }
    }
}

static void read_int64(const zuray_view *w, int64_t from, int64_t n, int64_t *out)
{
    if (w->is_null) { for (int64_t i = 0; i < n; i++) out[i] = NULL_I64; return; }
    memcpy(out, (const int64_t *)w->data + from, (size_t)n * sizeof *out);
}

ray_t *zuray_read(const zuray_view *w, void *out, int na_int, double na_double)
{
    zuray_r_storage storage = zuray_storage(w->type);
    for (int64_t done = 0; done < w->n;) {
        int64_t m = w->n - done < CHUNK ? w->n - done : CHUNK;
        if (storage == ZURAY_AS_DOUBLE) read_double(w, done, m, (double *)out + done, na_double);
        else if (storage == ZURAY_AS_INT64) read_int64(w, done, m, (int64_t *)out + done);
        else read_int(w, done, m, (int *)out + done, na_int);
        done += m;
        ray_t *stop = pause_work(done, w->n);
        if (stop) return stop;
    }
    return NULL;
}

static int guid_text(const uint8_t *id, char *out)
{
    static const char hex[] = "0123456789abcdef";
    int any = 0;
    for (int i = 0; i < 16; i++) {
        if (i == 4 || i == 6 || i == 8 || i == 10) *out++ = '-';
        *out++ = hex[id[i] >> 4];
        *out++ = hex[id[i] & 15];
        any |= id[i];
    }
    return any; /* the null is all zeros */
}

void zuray_read_text(const zuray_view *w, int64_t from, int64_t n, zuray_text_out *out, char *guid)
{
    const uint8_t *data = w->data;
    ray_sym_domain_t *dom = w->type == RAY_SYM && !w->is_atom ? ray_sym_vec_domain(w->obj) : NULL;
    for (int64_t i = 0; i < n; i++) {
        out[i].s = NULL;
        out[i].len = 0;
        if (w->is_null) continue;
        if (w->type == RAY_GUID) {
            char *text = guid + i * ZURAY_GUID_TEXT;
            if (!guid_text(data + (from + i) * 16, text)) continue;
            out[i].s = text;
            out[i].len = ZURAY_GUID_TEXT;
        } else if (w->type == RAY_STR && !w->is_atom) {
            out[i].s = ray_str_vec_get(w->obj, from + i, &out[i].len);
        } else {
            ray_t *s = w->obj;
            if (dom) s = ray_sym_domain_str(dom, ray_read_sym(data, from + i, RAY_SYM, w->obj->attrs));
            else if (w->type == RAY_SYM) s = ray_sym_str(w->cell.i64);
            if (!s) continue;
            out[i].s = ray_str_ptr(s);
            out[i].len = ray_str_len(s);
        }
        if (out[i].len == 0) out[i].s = NULL; /* "" is the null */
    }
}
