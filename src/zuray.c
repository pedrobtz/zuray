#define R_NO_REMAP
#include <R.h>
#include <Rinternals.h>
#include <R_ext/Rdynload.h>
#include <R_ext/Visibility.h>

/* No entry points yet. Registering none, with dynamic lookup off, means each
 * one added later has to be listed here before R can reach it. */
void attribute_visible R_init_zuray(DllInfo *dll)
{
    R_registerRoutines(dll, NULL, NULL, NULL, NULL);
    R_useDynamicSymbols(dll, FALSE);
}
