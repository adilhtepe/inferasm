"""Start Open WebUI on 127.0.0.1, for the names of this machine only.

    python3 -I webui.py <port>        its settings are in the environment (install.sh, run_webui)

Open WebUI does not look at the Host of a request.  Without a login, a web page whose name is
made to mean 127.0.0.1 while it is open (DNS rebinding) could then read every chat.
"""
import os
import sys

import uvicorn
from starlette.middleware.trustedhost import TrustedHostMiddleware

os.environ["FROM_INIT_PY"] = "true"         # as open_webui's own "serve" does
from open_webui.main import app             # noqa: E402

uvicorn.run(TrustedHostMiddleware(app, allowed_hosts=["127.0.0.1", "localhost"]),
            host="127.0.0.1", port=int(sys.argv[1]), forwarded_allow_ips="127.0.0.1")
