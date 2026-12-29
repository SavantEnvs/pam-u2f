/* Known-answer oracle for mayhem/test.sh: prints parsed values; test.sh diffs them against golden output. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <security/pam_appl.h>

#include "cfg.h"
#include "util.h"

static int show_devices(const char *path, int ssh, const char *user) {
  cfg_t cfg;
  unsigned n = 0;
  device_t *dev;
  int rc;

  memset(&cfg, 0, sizeof(cfg));
  cfg.auth_file = path;
  cfg.max_devs = 4;
  cfg.sshformat = ssh;
  dev = calloc(cfg.max_devs, sizeof(*dev));
  if (dev == NULL)
    return 1;
  rc = get_devices_from_authfile(&cfg, user, dev, &n);
  printf("authfile %s rc=%d ndevs=%u\n", strrchr(path, '/') + 1, rc == PAM_SUCCESS, n);
  for (unsigned i = 0; i < n; i++)
    printf("  dev%u cose=%s attr=%s old=%d kh=%s pk=%s\n", i, dev[i].coseType,
           dev[i].attributes, dev[i].old_format, dev[i].keyHandle,
           dev[i].publicKey);
  free_devices(dev, n);
  return 0;
}

int main(int argc, char **argv) {
  const char *args[] = {"debug",          "debug_file=stdout",
                        "debug_file=stderr", "max_devices=3",
                        "origin=pam://oracle", "sshformat",
                        "authfile=/nonexistent/keys"};
  cfg_t cfg;
  int rc;

  if (argc != 4)
    return 2;
  memset(&cfg, 0, sizeof(cfg));
  rc = cfg_init(&cfg, 0, 7, args);
  printf("cfg rc=%d debug=%d max=%u ssh=%d origin=%s authfile=%s debug_file_is_stderr=%d\n",
         rc == PAM_SUCCESS, cfg.debug, cfg.max_devs, cfg.sshformat, cfg.origin,
         cfg.auth_file, cfg.debug_file == stderr);
  cfg_free(&cfg);

  char path[4096];
  snprintf(path, sizeof(path), "%s/ssh_credential.cred", argv[1]);
  if (show_devices(path, 1, argv[3]))
    return 1;
  snprintf(path, sizeof(path), "%s/old_credential.cred", argv[1]);
  if (show_devices(path, 0, argv[2]))
    return 1;
  return 0;
}
