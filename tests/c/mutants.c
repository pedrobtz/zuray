/* What Mull runs for each mutant of the package's own C: tests/c/mutants.sh, which runs
 * the C tests and the R tests. All mutants are in this program too, for Mull to find
 * them, and an environment variable switches one on wherever it is linked in. */
#include <unistd.h>

int main(void)
{
    execl(ZT_HERE "/mutants.sh", "mutants.sh", (char *)0);
    return 2;
}
