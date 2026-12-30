## 0.2.2

- Version bump only: released together with fp_server 0.2.2.

## 0.2.1

- Released with fp_sdk 0.2.1, no other changes.

## 0.2.0

- Does nothing in release builds: it records nothing and prints nothing.

## 0.1.0

- `simulate_network` conditions now apply to mocked requests too: `offline`
  fails a URL `mock_http_response` answers (no request reaches a server), and
  `slow_3g`/`fast_4g` delay a mocked answer as well. The mocks are kept —
  `normal` brings them back.
- `mock_http_response(error: "timeout" | "connection")`: `DioPilotInterceptor.mock(pattern, error: ...)` fails matching requests with a receive timeout or a connection error instead of a response; such failures are marked as mocked in `get_network_logs`.

### Initial plugin tools

- First release: `get_network_logs`, `mock_http_response`, `simulate_network` for apps using dio.
