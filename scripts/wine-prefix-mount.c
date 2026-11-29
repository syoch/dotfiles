/* Tiny setuid helper for Wine job overlay mounts.
 *
 * Only two operations, selected by argv[1]:
 *   wine-prefix-mount mount <job>   -> mount golden over <job> in /wine/jobs
 *   wine-prefix-mount umount <job>  -> unmount it
 *   wine-prefix-mount clean <job>   -> umount (if mounted) and rm -rf the job dir
 *
 * Security:
 *   - Runs setuid root via security.wrappers (which scrubs LD_PRELOAD etc.).
 *   - `job` must match ^[A-Za-z0-9_-]+$ (no '/', '.', or shell metacharacters),
 *     so it cannot escape /wine/jobs.
 *   - All paths are hardcoded; the caller supplies only the job name.
 *   - No shell, no environment-derived paths.
 */
#define _GNU_SOURCE
#include <ctype.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/mount.h>
#include <sys/wait.h>

extern char **environ;

#define JOBS "/wine/jobs"
#define GOLDEN "/wine/golden"

static int valid_job(const char *s) {
  if (!s || !*s || strlen(s) > 64) return 0;
  for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
    if (!(isalnum(*p) || *p == '_' || *p == '-')) return 0;
  }
  return 1;
}

int main(int argc, char **argv) {
  if (argc != 3) {
    fprintf(stderr, "usage: %s {mount|umount} <job>\n", argv[0]);
    return 2;
  }
  const char *op = argv[1];
  const char *job = argv[2];
  if (!valid_job(job)) {
    fprintf(stderr, "invalid job name\n");
    return 2;
  }

  /* job is at most 64 chars (enforced below), so 256-byte buffers suffice. */
  char base[256], upper[256], work[256], merged[256], opts[768];
  snprintf(base, sizeof(base), "%s/%s", JOBS, job);
  snprintf(upper, sizeof(upper), "%s/upper", base);
  snprintf(work, sizeof(work), "%s/work", base);
  snprintf(merged, sizeof(merged), "%s/merged", base);
  snprintf(opts, sizeof(opts), "lowerdir=%s,upperdir=%s,workdir=%s", GOLDEN, upper, work);

  if (strcmp(op, "mount") == 0) {
    if (mount("overlay", merged, "overlay", 0, opts) != 0) {
      perror("mount overlay");
      return 1;
    }
  } else if (strcmp(op, "umount") == 0) {
    if (umount(merged) != 0) {
      perror("umount");
      return 1;
    }
  } else if (strcmp(op, "clean") == 0) {
    /* Best-effort unmount, then remove the whole job dir as root. */
    umount(merged);
    pid_t pid = fork();
    if (pid == 0) {
      char *const rmargv[] = { "/run/current-system/sw/bin/rm", "-rf", base, NULL };
      execve(rmargv[0], rmargv, environ);
      _exit(127);
    }
    if (pid < 0) {
      perror("fork");
      return 1;
    }
    int status;
    waitpid(pid, &status, 0);
    return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
  } else {
    fprintf(stderr, "unknown operation: %s\n", op);
    return 2;
  }
  return 0;
}
