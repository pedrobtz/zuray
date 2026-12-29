/* The networking and REPL functions the engine links to, for a build without
 * them (design D4). Each answers what upstream's own answers when no
 * connection exists, or an error that says why. Upstream's headers declare
 * them, so a changed signature stops the build. */
#include <rayforce.h>
#include <string.h>

#include "app/repl.h"
#include "core/ipc.h"
#include "core/mcast.h"
#include "core/poll.h"
#include "core/sock.h"

#define UNUSED(x) ((void)(x))

static ray_t *absent(const char *name)
{
    return ray_error("nyi", "%s: this build of the engine has no networking", name);
}

/* ---- IPC ---------------------------------------------------------------- */

ray_poll_t *ray_ipc_active_poll(void) { return NULL; }
ray_poll_t *ray_ipc_context_poll(void) { return NULL; }
bool ray_ipc_auto_journal_eval(void) { return false; }
bool ray_ipc_set_auto_journal_eval(bool enabled) { UNUSED(enabled); return false; }
void ray_ipc_settings_reset(void) {}

int64_t ray_ipc_current_handle(void) { return -1; }
bool ray_ipc_current_open(void) { return false; }
int64_t ray_ipc_handle_bound(void) { return 0; }
void ray_ipc_mark_request_args(ray_t *msg) { UNUSED(msg); }
int ray_ipc_request_kind(void) { return -1; }
bool ray_ipc_request_peer_gone(void) { return false; }

ray_t *ray_ipc_parse_open_opts_full(ray_t *arg, ray_ipc_open_opts_t *out)
{
    UNUSED(arg); UNUSED(out);
    return absent(".ipc.open");
}

int64_t ray_ipc_connect_with(const char *host, uint16_t port, const char *user,
                             const char *password, const ray_ipc_open_opts_t *opts)
{
    UNUSED(host); UNUSED(port); UNUSED(user); UNUSED(password); UNUSED(opts);
    return RAY_IPC_ERR_TRANSPORT; /* "transport none unavailable" */
}

int64_t ray_ipc_listen_at(ray_poll_t *poll, const char *host, uint16_t port)
{
    UNUSED(poll); UNUSED(host); UNUSED(port);
    return -1;
}

void ray_ipc_close(int64_t handle) { UNUSED(handle); }

ray_t *ray_ipc_send_timeout(int64_t handle, ray_t *msg, int64_t timeout_ms)
{
    UNUSED(handle); UNUSED(msg); UNUSED(timeout_ms);
    return absent(".ipc.send");
}

ray_err_t ray_ipc_send_async(int64_t handle, ray_t *msg)
{
    UNUSED(handle); UNUSED(msg);
    return RAY_ERR_IO;
}

ray_err_t ray_ipc_tx_info(int64_t handle, ray_ipc_tx_info_t *out)
{
    UNUSED(handle); UNUSED(out);
    return RAY_ERR_IO;
}

void ray_ipc_tx_limit_get(int64_t *bytes, int64_t *frames)
{
    if (bytes) *bytes = 0;
    if (frames) *frames = 0;
}

ray_err_t ray_ipc_tx_limit_set(int64_t bytes, int64_t frames)
{
    UNUSED(bytes); UNUSED(frames);
    return RAY_ERR_NYI;
}

ray_err_t ray_ipc_tx_limit_set_handle(int64_t handle, int64_t bytes, int64_t frames)
{
    UNUSED(handle); UNUSED(bytes); UNUSED(frames);
    return RAY_ERR_NYI;
}

const char *ray_ipc_xport_kind_name(int kind) { UNUSED(kind); return "none"; }
int ray_ipc_xport_policy_get(void) { return RAY_IPC_XPORT_AUTO; }
const char *ray_ipc_xport_policy_name(int policy) { UNUSED(policy); return "none"; }
bool ray_ipc_xport_policy_set(int policy) { UNUSED(policy); return false; }
int ray_ipc_xport_policy_parse(const char *s, size_t n) { UNUSED(s); UNUSED(n); return -1; }

/* A journal whose records are compressed is reported as unreadable: a length
 * of 0 is what a damaged record gives. */
size_t ray_ipc_decompress(const uint8_t *src, size_t clen, uint8_t *dst, size_t dst_len)
{
    UNUSED(src); UNUSED(clen); UNUSED(dst); UNUSED(dst_len);
    return 0;
}

/* ---- sockets and the event loop ----------------------------------------- */

void ray_poll_empty(ray_poll_t *poll) { UNUSED(poll); }

int ray_poll_listener_port(ray_poll_t *poll, int64_t id)
{
    UNUSED(poll); UNUSED(id);
    return -1;
}

int ray_sock_listen_name(ray_sock_t fd, char *host, size_t cap)
{
    UNUSED(fd);
    if (cap) host[0] = '\0';
    return -1;
}

/* Only text, so it works: "HOST:REST" or "[V6]:REST". A malformed address is
 * then reported as such, and a good one as what this build cannot reach. */
bool ray_sock_split_host(const char *s, size_t len, const char **host, size_t *host_len,
                         size_t *rest)
{
    int v6 = len > 0 && s[0] == '[';
    const char *end = memchr(s, v6 ? ']' : ':', len);
    if (!end) return false;
    const char *colon = end + v6;
    if (colon >= s + len || *colon != ':') return false;
    *host = s + v6;
    *host_len = (size_t)(end - *host);
    *rest = (size_t)(colon - s) + 1;
    return true;
}

/* ---- multicast ---------------------------------------------------------- */

ray_t *ray_mcast_sub(ray_poll_t *poll, int64_t handle, ray_t *topic, ray_t *filter)
{
    UNUSED(poll); UNUSED(handle); UNUSED(topic); UNUSED(filter);
    return absent(".mc.sub");
}

ray_t *ray_mcast_unsub(ray_poll_t *poll, int64_t handle, ray_t *topic)
{
    UNUSED(poll); UNUSED(handle); UNUSED(topic);
    return absent(".mc.unsub");
}

ray_t *ray_mcast_pub(ray_poll_t *poll, ray_t *topic, ray_t *payload)
{
    UNUSED(poll); UNUSED(topic); UNUSED(payload);
    return absent(".mc.pub");
}

ray_t *ray_mcast_stats(ray_poll_t *poll)
{
    UNUSED(poll);
    return absent(".mc.stats");
}

/* ---- REPL --------------------------------------------------------------- */

ray_t *ray_repl_connect_fn(ray_t *arg) { UNUSED(arg); return absent(".repl.connect"); }

ray_t *ray_repl_disconnect_fn(ray_t **args, int64_t n)
{
    UNUSED(args); UNUSED(n);
    return absent(".repl.disconnect");
}

ray_t *ray_repl_complete_fn(ray_t *arg) { UNUSED(arg); return absent(".repl.complete"); }
void ray_repl_runtime_end(void) {}
