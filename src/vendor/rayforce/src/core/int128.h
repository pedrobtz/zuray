/* 128-bit integers, a GNU extension. __extension__ says that it is meant, so a
 * build with -pedantic accepts it. It cannot stand in a cast, hence the names.
 * This header includes nothing: some files test RAY_OS_WINDOWS before
 * core/platform.h has defined it, and would change if this brought it in. */
#ifndef RAY_INT128_H
#define RAY_INT128_H

__extension__ typedef __int128 ray_i128;
__extension__ typedef unsigned __int128 ray_u128;

#endif
