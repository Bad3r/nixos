/* tcpdump.nix defines PROGRAM. */
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static char real_prog[] = PROGRAM;

/* SHORTOPTS (tcpdump.c:696) expanded, restricted to the ":"-suffixed
   entries. `b` is a counter (tcpdump.c:1766); listing it would make
   `-b -z cmd` consume the -z as an argument and let it through. */
static const char optarg_chars[] = "BcCEFGijmMQrsTVwWyzZ";

int main(int argc, char **argv)
{
  int i;

  for (i = 1; i < argc; i++) {
    const char *arg = argv[i];
    const char *c;

    /* nixpkgs builds against glibc getopt_long, which permutes, so
       an operand does not end option parsing. A lone "-" is an
       operand. */
    if (arg[0] != '-' || arg[1] == '\0')
      continue;
    if (arg[1] == '-') {
      if (arg[2] == '\0')
        break;
      /* longopts[] (tcpdump.c:729) has no alias for -z. A long
         option never consumes the next element here, because
         guessing wrong would hide `--help -z cmd`. */
      continue;
    }

    for (c = arg + 1; *c != '\0'; c++) {
      if (*c == 'z' && geteuid() != 0) {
        fputs("tcpdump: -z is refused by the capability wrapper\n", stderr);
        return 1;
      }
      if (strchr(optarg_chars, *c) != NULL) {
        if (c[1] == '\0')
          i++;
        break;
      }
    }
  }

  /* execve(2) permits argc == 0, where argv[0] is the NULL terminator. */
  if (argc > 0)
    argv[0] = real_prog;
  execv(real_prog, argv);
  perror(real_prog);
  return 127;
}
