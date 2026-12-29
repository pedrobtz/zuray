/* Tests of src/zuray_convert.c: R's plain values to the engine's vectors and
 * back, without R. What the engine holds is compared with what it prints, so
 * that an error in one direction cannot hide one in the other. */
#include "zuray_convert.h"

#include <limits.h>
#include <math.h>

#include "mem/heap.h"
#include "table/sym.h"

#include "cases.h"

#define COUNT(x) ((int64_t)(sizeof(x) / sizeof *(x)))

/* ---- helpers ------------------------------------------------------------ */

static zuray_source doubles(zuray_kind kind, const double *x)
{
    return (zuray_source){.kind = kind, .scale = 1, .data = x};
}

/* A vector of the values, which must all fit. */
static ray_t *filled(const zuray_source *src, int64_t n)
{
    zuray_reason why;
    CHECK(zuray_check(src, 0, n, &why) == -1 && why == ZURAY_OK);
    ray_t *v = zuray_new_vector(src->kind, n);
    CHECK(!RAY_IS_ERR(v));
    CHECK(zuray_fill_vector(v, src, n) == NULL);
    CHECK(v->len == n && v->type == zuray_engine_type(src->kind));
    return v;
}

static int holds(const zuray_source *src, int64_t n, const char *want)
{
    ray_t *v = filled(src, n);
    int same = strcmp(shown(v), want) == 0;
    if (!same) say("  holds %s, not %s\n", shown(v), want);
    ray_release(v);
    return same;
}

/* Why one value is refused, or ZURAY_OK. */
static zuray_reason why_not(zuray_kind kind, double x)
{
    zuray_source src = doubles(kind, &x);
    zuray_reason why;
    int64_t row = zuray_check(&src, 0, 1, &why);
    CHECK(row == (why ? 0 : -1));
    return why;
}

/* What one value is in the engine, in its own unit. */
static int64_t cell(zuray_kind kind, double x)
{
    zuray_source src = doubles(kind, &x);
    ray_t *v = filled(&src, 1);
    int64_t got = ray_elem_size(v->type) == 4 ? ((int32_t *)ray_data(v))[0] : ((int64_t *)ray_data(v))[0];
    ray_release(v);
    return got;
}

static double back(const ray_t *v, int64_t i)
{
    zuray_view w;
    double out[8] = {0};
    CHECK(zuray_view_of((ray_t *)v, &w) && w.n <= 8);
    CHECK(zuray_read(&w, out, -1, -7) == NULL);
    return out[i];
}

static int64_t used(void)
{
    ray_mem_stats_t mem;
    ray_mem_stats(&mem);
    return (int64_t)(mem.bytes_allocated + mem.direct_bytes);
}

/* ---- R to engine -------------------------------------------------------- */

static void in_known(void)
{
    ray_runtime_t *rt = start();
    const int ints[] = {1, INT_MIN, -5}, bools[] = {0, 1, 7};
    const int64_t longs[] = {INT64_MAX, INT64_MIN, -INT64_MAX};
    zuray_source src = {.kind = ZURAY_INTEGER, .is_int = 1, .data = ints};
    CHECK(holds(&src, 3, "[1 0Ni -5]"));
    src = (zuray_source){.kind = ZURAY_LOGICAL, .is_int = 1, .data = bools};
    CHECK(holds(&src, 3, "[false true true]"));
    src = (zuray_source){.kind = ZURAY_INTEGER64, .data = longs};
    CHECK(holds(&src, 3, "[9223372036854775807 0Nl -9223372036854775807]"));

    const double dbl[] = {1.5, NAN, -0.25};
    src = doubles(ZURAY_DOUBLE, dbl);
    CHECK(holds(&src, 3, "[1.5 0Nf -0.25]"));
    const double days[] = {0, -1, 10957, NAN, 19782};
    src = doubles(ZURAY_DATE, days);
    CHECK(holds(&src, 5, "[1970.01.01 1969.12.31 2000.01.01 0Nd 2024.02.29]"));
    const double secs[] = {-0.5, 946684800, NAN, 1709210096.123456};
    src = doubles(ZURAY_DATETIME, secs);
    CHECK(holds(&src, 4, "[1969.12.31D23:59:59.500000000 2000.01.01D00:00:00.000000000 0Np "
                         "2024.02.29D12:34:56.123456000]"));
    const double mins[] = {1.5, NAN, -0.5};
    src = doubles(ZURAY_DURATION, mins);
    src.scale = 60;
    CHECK(holds(&src, 3, "[0D00:01:30.000000000 0Nn -0D00:00:30.000000000]"));
    const double times[] = {0, 86399.999, NAN, -1.5, 90000};
    src = doubles(ZURAY_TIME, times);
    CHECK(holds(&src, 5, "[00:00:00.000 23:59:59.999 0Nt -00:00:01.500 25:00:00.000]"));

    /* Dates and times that R keeps as integers. */
    const int whole[] = {19782, INT_MIN, 1709210097};
    src = (zuray_source){.kind = ZURAY_DATE, .is_int = 1, .scale = 1, .data = whole};
    CHECK(holds(&src, 2, "[2024.02.29 0Nd]"));
    src.kind = ZURAY_DATETIME;
    CHECK(holds(&src, 3, "[1970.01.01D05:29:42.000000000 0Np 2024.02.29D12:34:57.000000000]"));
    ray_runtime_destroy(rt);
}

/* The last value that fits and the first that does not, both ways. */
static void in_limits(void)
{
    ray_runtime_t *rt = start();
    CHECK(cell(ZURAY_DATE, 2147483647.0 + 10957) == INT32_MAX);
    CHECK(why_not(ZURAY_DATE, 2147483648.0 + 10957) == ZURAY_RANGE);
    CHECK(cell(ZURAY_DATE, -2147483647.0 + 10957) == -INT32_MAX);
    CHECK(why_not(ZURAY_DATE, -2147483648.0 + 10957) == ZURAY_RANGE); /* the null */
    CHECK(why_not(ZURAY_DATE, 1e300) == ZURAY_RANGE);

    CHECK(cell(ZURAY_TIME, 2147483.647) == INT32_MAX);
    CHECK(why_not(ZURAY_TIME, 2147483.648) == ZURAY_RANGE);
    CHECK(cell(ZURAY_TIME, -2147483.647) == -INT32_MAX);
    CHECK(why_not(ZURAY_TIME, -2147483.648) == ZURAY_RANGE);

    const int64_t ns = 1000000000;
    CHECK(cell(ZURAY_DURATION, 9223372036.0) == 9223372036 * ns);
    CHECK(cell(ZURAY_DURATION, 9223372036.5) == 9223372036 * ns + ns / 2);
    CHECK(why_not(ZURAY_DURATION, 9223372036.8548) == ZURAY_RANGE);
    CHECK(why_not(ZURAY_DURATION, 9223372037.0) == ZURAY_RANGE);
    CHECK(cell(ZURAY_DURATION, -9223372036.0) == -9223372036 * ns);
    CHECK(cell(ZURAY_DURATION, -9223372036.5) == -9223372036 * ns - ns / 2);
    CHECK(why_not(ZURAY_DURATION, -9223372036.8548) == ZURAY_RANGE);
    CHECK(why_not(ZURAY_DURATION, -9223372037.0) == ZURAY_RANGE);
    CHECK(why_not(ZURAY_DURATION, 1e300) == ZURAY_RANGE);

    const double y2000 = 946684800;
    CHECK(cell(ZURAY_DATETIME, y2000 + 9223372036.0) == 9223372036 * ns);
    CHECK(why_not(ZURAY_DATETIME, y2000 + 9223372037.0) == ZURAY_RANGE);
    CHECK(cell(ZURAY_DATETIME, y2000 - 9223372036.0) == -9223372036 * ns);
    CHECK(why_not(ZURAY_DATETIME, y2000 - 9223372037.0) == ZURAY_RANGE);

    /* A unit of time whose seconds overflow a double. */
    double weeks = 1e308;
    zuray_source src = doubles(ZURAY_DURATION, &weeks);
    src.scale = 604800;
    zuray_reason why;
    CHECK(zuray_check(&src, 0, 1, &why) == 0 && why == ZURAY_RANGE);
    ray_runtime_destroy(rt);
}

static void in_rounding(void)
{
    ray_runtime_t *rt = start();
    /* To the nearest nanosecond where doubles are finer than that. */
    CHECK(cell(ZURAY_DURATION, 1.0000000014) == 1000000001);
    CHECK(cell(ZURAY_DURATION, 1.0000000016) == 1000000002);
    CHECK(cell(ZURAY_DURATION, -1.0000000014) == -1000000001);
    CHECK(cell(ZURAY_DURATION, 0.9999999996) == 1000000000);
    /* Two times that one double stands for: the whole microsecond. */
    CHECK(1709210096.123456 == 1709210096.123456001);
    CHECK(cell(ZURAY_DATETIME, 1709210096.123456) % 1000 == 0);
    CHECK(cell(ZURAY_DATETIME, 1709210096.999999) % 1000 == 0);
    /* The next double is no whole microsecond, and is not made one. */
    CHECK(cell(ZURAY_DATETIME, nextafter(1709210096.123456, INFINITY)) % 1000 == 240);

    CHECK(cell(ZURAY_TIME, 0.1 + 0.2) == 300);
    CHECK(cell(ZURAY_TIME, 36000.1 - 36000) == 100);
    CHECK(why_not(ZURAY_TIME, 0.0005) == ZURAY_FRACTION);
    CHECK(why_not(ZURAY_TIME, 1 + 1e-6) == ZURAY_FRACTION);
    CHECK(why_not(ZURAY_TIME, 1 - 1e-9) == ZURAY_FRACTION);
    CHECK(why_not(ZURAY_DATE, 0.5) == ZURAY_FRACTION);
    CHECK(why_not(ZURAY_DATE, -1e-9) == ZURAY_FRACTION);
    ray_runtime_destroy(rt);
}

/* The row reported is the first bad one, wherever the blocks end. */
static void in_first_bad(void)
{
    static const int64_t rows[] = {0, 1, 511, 512, 513, 1500, 1999};
    double x[2000] = {0};
    int lgl[2000] = {0};
    for (int64_t i = 0; i < COUNT(rows); i++) {
        zuray_reason why;
        x[1999] = x[rows[i]] = INFINITY;
        zuray_source src = doubles(ZURAY_DOUBLE, x);
        CHECK(zuray_check(&src, 0, 2000, &why) == rows[i] && why == ZURAY_INFINITE);
        CHECK(zuray_check(&src, rows[i], 2000 - rows[i], &why) == rows[i]);
        CHECK(zuray_check(&src, 0, rows[i], &why) == -1 && why == ZURAY_OK);
        src.lossy = 1;
        CHECK(zuray_check(&src, 0, 2000, &why) == -1);
        x[1999] = x[rows[i]] = 0;

        lgl[rows[i]] = INT_MIN;
        src = (zuray_source){.kind = ZURAY_LOGICAL, .is_int = 1, .data = lgl};
        CHECK(zuray_check(&src, 0, 2000, &why) == rows[i] && why == ZURAY_NA);
        lgl[rows[i]] = 0;
    }
}

/* Every kind of NaN is the engine's null, and says so to the engine; infinity
 * is when asked; -0 stays. */
static void in_nulls(void)
{
    ray_runtime_t *rt = start();
    static const zuray_kind kinds[] = {ZURAY_DOUBLE, ZURAY_DATE, ZURAY_DATETIME, ZURAY_DURATION,
                                       ZURAY_TIME};
    union { uint64_t bits; double x; } r_na = {UINT64_C(0x7ff00000000007a2)},
                                       negative = {UINT64_C(0xfff8000000000001)};
    const double x[] = {1, r_na.x, negative.x, NAN, INFINITY, -INFINITY};
    for (int64_t k = 0; k < COUNT(kinds); k++) {
        CHECK(why_not(kinds[k], INFINITY) == ZURAY_INFINITE);
        CHECK(why_not(kinds[k], -INFINITY) == ZURAY_INFINITE);
        zuray_source src = doubles(kinds[k], x);
        ray_t *v = filled(&src, 1);
        CHECK(!(v->attrs & RAY_ATTR_HAS_NULLS));
        ray_release(v);
        src.lossy = 1;
        v = filled(&src, COUNT(x));
        CHECK(v->attrs & RAY_ATTR_HAS_NULLS);
        CHECK(!ray_vec_is_null(v, 0));
        for (int i = 1; i < COUNT(x); i++) CHECK(ray_vec_is_null(v, i) && back(v, i) == -7);
        ray_release(v);
    }
    const double zero = -0.0;
    zuray_source src = doubles(ZURAY_DOUBLE, &zero);
    ray_t *v = filled(&src, 1);
    CHECK(signbit(back(v, 0)));
    ray_release(v);
    ray_runtime_destroy(rt);
}

/* ---- text --------------------------------------------------------------- */

static void text_in(void)
{
    ray_runtime_t *rt = start();
    zuray_cache *cache = calloc(1, sizeof *cache);
    const zuray_text_in text[] = {{"a", 1, 1}, {NULL, 0, 0}, {"a.b c", 5, 1},
        {"h\xc3\xa9", 3, 1}, {"", 0, 1}, {"longer than twelve bytes", 24, 1}, {"a", 1, 1}};
    static const char *const want[] = {"[a ' a.b c h\xc3\xa9 ' longer than twelve bytes a]",
        "[\"a\" \"\" \"a.b c\" \"h\xc3\xa9\" \"\" \"longer than twelve bytes\" \"a\"]"};
    for (int k = 0; k < 2; k++) {
        ray_t *v = zuray_new_vector(k ? ZURAY_STRING : ZURAY_SYMBOL, COUNT(text));
        /* In two calls, as src/zuray.c does it. */
        CHECK(zuray_fill_text(&v, text, 3, cache) == NULL);
        CHECK(zuray_fill_text(&v, text + 3, COUNT(text) - 3, cache) == NULL);
        CHECK(v->len == COUNT(text) && (v->attrs & RAY_ATTR_HAS_NULLS));
        if (strcmp(shown(v), want[k]) != 0) { failures++; say("  %s\n", shown(v)); }
        ray_release(v);
        v = zuray_new_vector(k ? ZURAY_STRING : ZURAY_SYMBOL, 1);
        CHECK(zuray_fill_text(&v, text, 1, cache) == NULL && !(v->attrs & RAY_ATTR_HAS_NULLS));
        ray_release(v);
    }
    /* "a.b c" is a value and does not put its parts in the symbol table. */
    CHECK(ray_sym_find("b c", 3) < 0);
    free(cache);
    ray_runtime_destroy(rt);
}

/* More strings than the cache has room for, and a buffer used again. */
static void text_cache(void)
{
    ray_runtime_t *rt = start();
    enum { N = 3 * ZURAY_CACHE };
    static char s[N][12];
    zuray_text_in *text = calloc(2 * N, sizeof *text);
    zuray_cache *cache = calloc(1, sizeof *cache);
    for (int i = 0; i < 2 * N; i++) {
        text[i] = (zuray_text_in){s[i % N], (uint32_t)snprintf(s[i % N], 12, "s%d", i % N), 1};
    }
    ray_t *v = zuray_new_vector(ZURAY_SYMBOL, 2 * N);
    CHECK(zuray_fill_text(&v, text, 2 * N, cache) == NULL);
    zuray_view w;
    zuray_text_out *out = calloc(2 * N, sizeof *out);
    CHECK(zuray_view_of(v, &w) && w.n == 2 * N);
    zuray_read_text(&w, 0, w.n, out, NULL);
    int wrong = 0;
    for (int i = 0; i < 2 * N; i++)
        wrong += out[i].len != text[i].len || memcmp(out[i].s, text[i].s, text[i].len) != 0;
    CHECK(wrong == 0);
    ray_release(v);

    char again[4] = "one";
    zuray_text_in t = {again, 3, 0};
    v = zuray_new_vector(ZURAY_SYMBOL, 2);
    CHECK(zuray_fill_text(&v, &t, 1, cache) == NULL);
    memcpy(again, "two", 3);
    CHECK(zuray_fill_text(&v, &t, 1, cache) == NULL);
    CHECK(strcmp(shown(v), "[one two]") == 0);
    ray_release(v);
    free(out); free(text); free(cache);
    ray_runtime_destroy(rt);
}

static void text_utf8(void)
{
    static const struct { const char *s; int ok; } t[] = {
        {"", 1}, {"ascii\x7f", 1}, {"\xc2\x80", 1}, {"\xdf\xbf", 1}, {"\xe0\xa0\x80", 1},
        {"\xed\x9f\xbf", 1}, {"\xee\x80\x80", 1}, {"\xf0\x90\x80\x80", 1}, {"\xf4\x8f\xbf\xbf", 1},
        {"\x80", 0}, {"\xc1\xbf", 0}, {"\xc2", 0}, {"\xc2" "a", 0}, {"\xe0\x9f\xbf", 0},
        {"\xe2\x82", 0}, {"\xe2\x82" "a", 0}, {"\xed\xa0\x80", 0}, {"\xf0\x8f\xbf\xbf", 0},
        {"\xf4\x90\x80\x80", 0}, {"\xf5\x80\x80\x80", 0}, {"\xf0\x9f\x98", 0}, {"\xff", 0}};
    for (int64_t i = 0; i < COUNT(t); i++)
        if (zuray_is_utf8(t[i].s, strlen(t[i].s)) != t[i].ok) { failures++; say("  utf8 %d\n", (int)i); }
}

/* ---- engine to R -------------------------------------------------------- */

/* `src` gives these doubles in R, nulls as -7. */
static int reads(const char *src, int8_t type, const double *want, int64_t n)
{
    ray_t *v = ray_eval_str(src);
    zuray_view w;
    double out[8];
    int ok = zuray_view_of(v, &w) && w.type == type && w.n == n &&
             zuray_storage(type) == ZURAY_AS_DOUBLE && zuray_read(&w, out, 0, -7) == NULL;
    for (int64_t i = 0; ok && i < n; i++) ok = out[i] == want[i];
    if (!ok) say("  %s reads as %.17g ..\n", src, n ? out[0] : 0);
    drop(v);
    return ok;
}
#define READS(src, type, ...) \
    CHECK(reads(src, type, (const double[]){__VA_ARGS__}, COUNT(((const double[]){__VA_ARGS__}))))

static int reads_int(const char *src, int8_t type, zuray_r_storage as, const int *want, int64_t n)
{
    ray_t *v = ray_eval_str(src);
    zuray_view w;
    int out[8];
    int ok = zuray_view_of(v, &w) && w.type == type && w.n == n && zuray_storage(type) == as &&
             zuray_read(&w, out, -7, 0) == NULL;
    for (int64_t i = 0; ok && i < n; i++) ok = out[i] == want[i];
    if (!ok) say("  %s reads as %d ..\n", src, n ? out[0] : 0);
    drop(v);
    return ok;
}
#define READS_INT(src, type, as, ...) \
    CHECK(reads_int(src, type, as, (const int[]){__VA_ARGS__}, COUNT(((const int[]){__VA_ARGS__}))))

/* Every type, as a single value and as a vector, with its null. */
static void out_numbers(void)
{
    ray_runtime_t *rt = start();
    READS_INT("true", RAY_BOOL, ZURAY_AS_LOGICAL, 1);
    READS_INT("[true false]", RAY_BOOL, ZURAY_AS_LOGICAL, 1, 0);
    READS_INT("0xff", RAY_U8, ZURAY_AS_INT, 255);
    READS_INT("(as 'U8 [0 255])", RAY_U8, ZURAY_AS_INT, 0, 255);
    READS_INT("(as 'I16 -32767)", RAY_I16, ZURAY_AS_INT, -32767);
    READS_INT("0Nh", RAY_I16, ZURAY_AS_INT, -7);
    READS_INT("(as 'I16 [32767 0Nl])", RAY_I16, ZURAY_AS_INT, 32767, -7);
    READS_INT("(as 'I32 5)", RAY_I32, ZURAY_AS_INT, 5);
    READS_INT("0Ni", RAY_I32, ZURAY_AS_INT, -7);
    READS_INT("(as 'I32 [2147483647 0Nl])", RAY_I32, ZURAY_AS_INT, 2147483647, -7);

    READS("(as 'F32 1.5)", RAY_F32, 1.5);
    READS("0Ne", RAY_F32, -7);
    READS("(as 'F32 [0.25 0Nf])", RAY_F32, 0.25, -7);
    READS("2.5", RAY_F64, 2.5);
    READS("0Nf", RAY_F64, -7);
    READS("[2.5 0Nf]", RAY_F64, 2.5, -7);
    READS("1969.12.31", RAY_DATE, -1);
    READS("0Nd", RAY_DATE, -7);
    READS("[2000.01.01 0Nd 2024.02.29]", RAY_DATE, 10957, -7, 19782);
    READS("(as 'DATE 2147483647)", RAY_DATE, 2147494604.0);
    READS("12:34:56.789", RAY_TIME, 45296.789);
    READS("0Nt", RAY_TIME, -7);
    READS("[00:00:00.001 0Nt]", RAY_TIME, 0.001, -7);
    READS("1969.12.31D23:59:59.500000000", RAY_TIMESTAMP, -0.5);
    READS("0Np", RAY_TIMESTAMP, -7);
    READS("[2024.02.29D12:34:56.123456000 0Np]", RAY_TIMESTAMP, 1709210096.123456, -7);
    READS("(as 'TIMESTAMP 9223372036854775807)", RAY_TIMESTAMP, 10170056836.854775807);
    READS("(as 'TIMESTAMP -9223372036854775807)", RAY_TIMESTAMP, -8276687236.854775807);
    READS("(as 'TIMESPAN -1)", RAY_TIMESPAN, -1e-9);
    READS("0Nn", RAY_TIMESPAN, -7);
    READS("(as 'TIMESPAN [1500000000 0Nl])", RAY_TIMESPAN, 1.5, -7);

    ray_t *v = ray_eval_str("[9223372036854775807 0Nl -1]");
    zuray_view w;
    int64_t out[3];
    CHECK(zuray_view_of(v, &w) && zuray_storage(w.type) == ZURAY_AS_INT64);
    CHECK(zuray_read(&w, out, 0, 0) == NULL);
    CHECK(out[0] == INT64_MAX && out[1] == INT64_MIN && out[2] == -1);
    ray_t *part = ray_vec_slice(v, 1, 2);
    CHECK(zuray_view_of(part, &w) && w.n == 2 && zuray_read(&w, out, 0, 0) == NULL);
    CHECK(out[0] == INT64_MIN && out[1] == -1);
    ray_release(part);
    ray_release(v);
    v = ray_eval_str("0Nl");
    CHECK(zuray_view_of(v, &w) && w.n == 1 && zuray_read(&w, out, 0, 0) == NULL && out[0] == INT64_MIN);
    ray_release(v);

    static const char *const others[] = {"{a: 1}", "(list 1 'a)", "(fn [x] x)", "+",
        "(table [a] (list [1]))"};
    for (int64_t i = 0; i < COUNT(others); i++) {
        v = ray_eval_str(others[i]);
        CHECK(!RAY_IS_ERR(v) && !zuray_view_of(v, &w));
        drop(v);
    }
    CHECK(!zuray_view_of(NULL, &w) && !zuray_view_of(RAY_NULL_OBJ, &w));
    ray_runtime_destroy(rt);
}

/* `src` gives these strings, joined with '|', and a null as '~'. */
static int reads_text(const char *src, int8_t type, const char *want)
{
    ray_t *v = ray_eval_str(src);
    zuray_view w;
    zuray_text_out out[8];
    char guid[8 * ZURAY_GUID_TEXT], all[256] = "";
    int ok = zuray_view_of(v, &w) && w.type == type && w.n <= 8;
    if (ok) zuray_read_text(&w, 0, w.n, out, guid);
    for (int64_t i = 0; ok && i < w.n; i++) {
        if (i) strcat(all, "|");
        if (out[i].s) strncat(all, out[i].s, out[i].len); else strcat(all, "~");
    }
    if (ok && strcmp(all, want) != 0) ok = 0;
    if (!ok) say("  %s reads as %s\n", src, all);
    drop(v);
    return ok;
}

static void out_text(void)
{
    ray_runtime_t *rt = start();
    CHECK(reads_text("'abc", RAY_SYM, "abc"));
    CHECK(reads_text("(as 'SYM \"\")", RAY_SYM, "~"));
    CHECK(reads_text("['a 'b 'a]", RAY_SYM, "a|b|a"));
    CHECK(reads_text("(take ['a 'b 'c] [1 2])", RAY_SYM, "b|c"));
    CHECK(reads_text("\"h\xc3\xa9\"", RAY_STR, "h\xc3\xa9"));
    CHECK(reads_text("\"\"", RAY_STR, "~"));
    CHECK(reads_text("[\"a\" \"\" \"longer than twelve bytes\"]", RAY_STR, "a|~|longer than twelve bytes"));
    CHECK(reads_text("0Ng", RAY_GUID, "~"));
    CHECK(reads_text("(as 'GUID \"01234567-89ab-cdef-0123-456789abcdef\")", RAY_GUID,
                     "01234567-89ab-cdef-0123-456789abcdef"));
    CHECK(reads_text("(as 'GUID [\"01234567-89ab-cdef-0123-456789abcdef\" \"\"])", RAY_GUID,
                     "01234567-89ab-cdef-0123-456789abcdef|~"));
    ray_runtime_destroy(rt);
}

/* A vector's first element as a single value, of every type R can make. */
static void first_element(void)
{
    ray_runtime_t *rt = start();
    static const char *const same[][2] = {{"[true false]", "true"}, {"[0Nl 1]", "0Nl"},
        {"[1.5]", "1.5"}, {"['a 'b]", "'a"}, {"[2024.02.29]", "2024.02.29"},
        {"[12:34:56.789]", "12:34:56.789"}, {"[2024.02.29D12:34:56.123456000]",
        "2024.02.29D12:34:56.123456000"}, {"(as 'TIMESPAN [5])", "(as 'TIMESPAN 5)"},
        {"[\"abc\"]", "\"abc\""}};
    for (int64_t i = 0; i < COUNT(same); i++) {
        ray_t *v = ray_eval_str(same[i][0]), *want = ray_eval_str(same[i][1]);
        int made = 0;
        ray_t *x = zuray_first(v, &made);
        CHECK(x->type == want->type && x->type < 0);
        char text[256];
        strcpy(text, shown(x));
        CHECK(strcmp(text, shown(want)) == 0);
        if (made) ray_release(x);
        ray_release(want);
        ray_release(v);
    }
    ray_runtime_destroy(rt);
}

/* ---- both ways ---------------------------------------------------------- */

static uint64_t seed = 20261229;
static double uniform(void) /* xorshift; 0 to 1 */
{
    seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17;
    return (double)(seed >> 11) / 9007199254740992.0;
}

/* A double that is at least 97 days from 1970 comes back as the same double:
 * those are more than a nanosecond apart. One nearer comes back to the
 * nanosecond. */
static void there_and_back(void)
{
    ray_runtime_t *rt = start();
    enum { N = 200000 };
    double *x = malloc(N * sizeof *x), *y = malloc(N * sizeof *y);
    for (int round = 0; round < 2; round++) {
        for (int i = 0; i < N; i++) {
            double far = 8388608 + uniform() * 8e9;
            x[i] = round ? (uniform() - 0.5) * 16777216 : uniform() < 0.5 ? far : -far;
            if (!round && i % 2) x[i] = floor(x[i]) + floor(uniform() * 1e6) / 1e6;
        }
        zuray_source src = doubles(ZURAY_DATETIME, x);
        ray_t *v = filled(&src, N);
        zuray_view w;
        CHECK(zuray_view_of(v, &w) && zuray_read(&w, y, 0, 0) == NULL);
        int wrong = 0;
        for (int i = 0; i < N; i++) wrong += round ? fabs(x[i] - y[i]) > 1e-9 : x[i] != y[i];
        CHECK(wrong == 0);
        ray_release(v);
    }
    free(x);
    free(y);
    ray_runtime_destroy(rt);
}

/* ---- stopping ----------------------------------------------------------- */

/* A copy that is told to stop ends within a block, says so, and leaves nothing
 * once its vector is released. */
static void interrupted(void)
{
    ray_runtime_t *rt = start();
    enum { N = 1000000 };
    double *x = calloc(N, sizeof *x);
    zuray_source src = doubles(ZURAY_DOUBLE, x);
    int64_t before = used();
    ray_t *v = zuray_new_vector(ZURAY_DOUBLE, N);
    ray_request_interrupt();
    CHECK(refuses(zuray_fill_vector(v, &src, N), "cancel"));
    CHECK(v->len > 0 && v->len < N / 2);
    zuray_view w;
    ray_clear_interrupt();
    CHECK(zuray_fill_vector(v, &src, N - v->len) == NULL && v->len == N);
    CHECK(zuray_view_of(v, &w));
    ray_request_interrupt();
    CHECK(refuses(zuray_read(&w, x, 0, 0), "cancel"));
    zuray_cache *cache = calloc(1, sizeof *cache);
    ray_t *s = zuray_new_vector(ZURAY_STRING, 1);
    const zuray_text_in text = {"longer than twelve bytes", 24, 1};
    CHECK(refuses(zuray_fill_text(&s, &text, 1, cache), "cancel"));
    ray_clear_interrupt();
    ray_release(s);
    ray_release(v);
    CHECK(used() == before);
    free(cache);
    free(x);
    ray_runtime_destroy(rt);
}

/* ---- main --------------------------------------------------------------- */

static const test_case cases[] = {
    CASE(in_known), CASE(in_limits), CASE(in_rounding), CASE(in_first_bad), CASE(in_nulls),
    CASE(text_in), CASE(text_cache), CASE(text_utf8), CASE(out_numbers), CASE(out_text),
    CASE(first_element), CASE(there_and_back), CASE(interrupted)};

int main(int argc, char **argv)
{
    return run_case(argc, argv, cases, sizeof cases / sizeof *cases);
}
