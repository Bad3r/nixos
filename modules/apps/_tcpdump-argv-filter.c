/* tcpdump.nix defines PROGRAM. */
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static char real_prog[] = PROGRAM;

/* SHORTOPTS in tcpdump.c expanded, restricted to the ":"-suffixed entries.
   `b` takes no argument; listing it would let `-bz cmd` through. */
static const char optarg_chars[] = "BcCEFGijmMQrsTVwWyzZ";

int main(int argc, char **argv)
{
  int i;

  for (i = 1; i < argc; i++) {
    const char *arg = argv[i];
    const char *c;

    /* Every element is checked, also after "--" and after an option that
       takes an argument: a long option before it may have consumed the "--"
       or the option, as in `--interface -- -z cmd`. The cost is refusing a
       value that looks like -z, as in `-w -z`. longopts[] in tcpdump.c has
       no alias for -z. glibc getopt_long permutes, so an operand does not
       end option parsing either. */
    if (arg[0] != '-' || arg[1] == '-')
      continue;

    for (c = arg + 1; *c != '\0'; c++) {
      if (*c == 'z' && geteuid() != 0) {
        fputs("tcpdump: -z is refused by the capability wrapper\n", stderr);
        return 1;
      }
      if (strchr(optarg_chars, *c) != NULL)
        break;
    }
  }

  /* execve(2) permits argc == 0, where argv[0] is the NULL terminator. */
  if (argc > 0)
    argv[0] = real_prog;
  execv(real_prog, argv);
  perror(real_prog);
  return 127;
}
