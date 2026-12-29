/* The conversion between R's vectors and the engine's, without R: tests/c
 * builds it as it is. The caller gives plain pointers to R's data.
 *
 * R to engine: zuray_check() finds the first value the engine cannot hold,
 * before anything is made there. zuray_fill_vector() and zuray_fill_text()
 * then fill an engine vector.
 *
 * Engine to R: zuray_view_of() reads a vector or a single value alike, and
 * zuray_read() and zuray_read_text() copy rows out of it. */
#ifndef ZURAY_CONVERT_H
#define ZURAY_CONVERT_H

#include <rayforce.h>
#include <stdint.h>

/* ---- R to engine -------------------------------------------------------- */

/* What an R column is, which fixes its engine type. */
typedef enum {
    ZURAY_LOGICAL,   /* int                      -> BOOL */
    ZURAY_INTEGER,   /* int                      -> I32 */
    ZURAY_DOUBLE,    /* double                   -> F64 */
    ZURAY_INTEGER64, /* int64_t                  -> I64 */
    ZURAY_DATE,      /* days since 1970          -> DATE */
    ZURAY_DATETIME,  /* seconds since 1970       -> TIMESTAMP */
    ZURAY_DURATION,  /* `scale` seconds per unit -> TIMESPAN */
    ZURAY_TIME,      /* likewise, since midnight -> TIME */
    ZURAY_SYMBOL,    /* text                     -> SYM */
    ZURAY_STRING,    /* text                     -> STR */
    /* zutempo's, which are whole nanoseconds. How it stores them is in its
     * design, section 4.1. */
    ZURAY_ZT_DATE,    /* int, days since 1970 -> DATE */
    ZURAY_ZT_INSTANT, /* seconds since 1970, and the nanoseconds in that second
                         (0 to 999,999,999), as a complex -> TIMESTAMP */
    ZURAY_ZT_TIME,    /* nanoseconds since midnight -> TIME */
    ZURAY_ZT_DURATION /* ten vectors, years to nanoseconds -> TIMESPAN */
} zuray_kind;

#define ZURAY_FIELDS 10 /* of a duration */

/* Why the engine cannot hold a value. */
typedef enum {
    ZURAY_OK,
    ZURAY_NA,       /* a missing logical */
    ZURAY_INFINITE,
    ZURAY_FRACTION, /* finer than the engine's type */
    ZURAY_RANGE,
    ZURAY_EMPTY,    /* "" */
    ZURAY_ENCODING, /* not UTF-8 */
    ZURAY_CALENDAR, /* years, months or weeks */
    ZURAY_INVALID   /* not a value of its class */
} zuray_reason;

/* A column of R's that is not text. */
typedef struct {
    zuray_kind kind;
    int is_int;       /* `data` holds int, not double or int64_t */
    int lossy;        /* an infinite value becomes a null */
    double scale;
    const void *data;
    const double *fields[ZURAY_FIELDS]; /* a duration's, in place of `data` */
} zuray_source;

/* The engine's type for a kind. */
int8_t zuray_engine_type(zuray_kind kind);

/* The first row in [from, from + n) that the engine cannot hold and why, or -1
 * and ZURAY_OK. */
int64_t zuray_check(const zuray_source *src, int64_t from, int64_t n, zuray_reason *why);

/* An empty vector with room for `n` rows: owned, or an owned error. */
ray_t *zuray_new_vector(zuray_kind kind, int64_t n);

/* Append `n` checked rows to `v`, which has room for them. NULL, or an owned
 * error: "cancel" when the engine was told to stop. */
ray_t *zuray_fill_vector(ray_t *v, const zuray_source *src, int64_t n);

/* One string of R's. */
typedef struct {
    const char *s;    /* NULL for NA */
    uint32_t len;
    int lasting;      /* `s` means this string for as long as the cache is used */
} zuray_text_in;

/* The symbols of strings met before, by address. Zero it first. */
#define ZURAY_CACHE 4096 /* a power of two */
typedef struct { struct { const void *key; int64_t id; } slot[ZURAY_CACHE]; } zuray_cache;
size_t zuray_cache_slot(const void *key);

/* As zuray_fill_vector(), for text. `*v` may move. */
ray_t *zuray_fill_text(ray_t **v, const zuray_text_in *text, int64_t n, zuray_cache *cache);

/* The first element as a single value. `*made` says whether to release it. */
ray_t *zuray_first(ray_t *v, int *made);

/* Whether `n` bytes are UTF-8, as R's validUTF8() has it. */
int zuray_is_utf8(const char *s, size_t n);

/* ---- engine to R -------------------------------------------------------- */

/* A vector, or a single value seen as a vector of one. It borrows from the
 * value, and from itself: do not copy it. */
typedef struct {
    ray_t *obj;
    int8_t type;  /* of the elements, positive */
    int64_t n;
    int is_null;  /* a single null */
    int is_atom;
    const void *data;
    union { uint8_t b[16]; int16_t i16; int32_t i32; int64_t i64; double f64; } cell;
} zuray_view;

/* 0 when `v` is neither, or of a type R has nothing for. */
int zuray_view_of(ray_t *v, zuray_view *w);

/* What holds the elements in R. */
typedef enum { ZURAY_AS_LOGICAL, ZURAY_AS_INT, ZURAY_AS_DOUBLE, ZURAY_AS_INT64,
               ZURAY_AS_TEXT } zuray_r_storage;
zuray_r_storage zuray_storage(int8_t type);

/* Copy all rows of what is not text into `out`. Dates are in days since 1970,
 * timestamps in seconds since 1970, times and timespans in seconds. A null is
 * the `na` given, or INT64_MIN, zuint's NA and bit64's. NULL, or an owned error: "cancel"
 * when the engine was told to stop. */
ray_t *zuray_read(const zuray_view *w, void *out, int na_int, double na_double);

/* Where a type goes as zutempo's class for it. */
typedef union {
    int *days;                    /* DATE to plain_date */
    double *ns;                   /* TIME to plain_time */
    double (*instant)[2];         /* TIMESTAMP to instant */
    double *fields[ZURAY_FIELDS]; /* TIMESPAN to duration: hours and below */
} zuray_exact;

/* As zuray_read(), for these four types and to the nanosecond. `*bad` is the
 * first row that the class cannot hold, where the copy ends, or -1. */
ray_t *zuray_read_exact(const zuray_view *w, const zuray_exact *out, int na_int, double na_double,
                        int64_t *bad);

/* A string of the engine's. `s` is NULL for a null, and lives as long as the
 * value does; a GUID's text is in `guid`. */
typedef struct { const char *s; size_t len; } zuray_text_out;
#define ZURAY_GUID_TEXT 36
/* Rows [from, from + n). `guid` has ZURAY_GUID_TEXT bytes for each, or is NULL
 * for another type. */
void zuray_read_text(const zuray_view *w, int64_t from, int64_t n, zuray_text_out *out, char *guid);

#endif
