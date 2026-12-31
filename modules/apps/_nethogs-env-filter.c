/* nethogs.nix defines PROGRAM. */
#include <stdio.h>
#include <string.h>
#include <unistd.h>

extern char **environ;

static char real_prog[] = PROGRAM;
/* The ncurses store database lacks system-profile entries such as xterm-kitty. */
static char terminfo_dirs[] = "TERMINFO_DIRS=/run/current-system/sw/share/terminfo";

int main(int argc, char **argv)
{
  char *envp[3] = { terminfo_dirs, NULL, NULL };
  char **e;

  for (e = environ; *e != NULL; e++) {
    if (strncmp(*e, "TERM=", 5) == 0) {
      envp[1] = *e;
      break;
    }
  }

  /* execve(2) permits argc == 0, where argv[0] is the NULL terminator. */
  if (argc > 0)
    argv[0] = real_prog;
  execve(real_prog, argv, envp);
  perror(real_prog);
  return 127;
}
