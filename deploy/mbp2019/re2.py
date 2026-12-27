"""Stand-in for google-re2 (no wheel for macOS 10.14). Only what open_webui.tools.knowledge_fs 0.14.3 uses."""
import re as _re
error = _re.error
class Options:
    def __init__(self):
        self.case_sensitive = True
        self.literal = False
        self.max_mem = 8 << 20
        self.log_errors = True
def compile(pattern, options=None):
    o = options or Options()
    return _re.compile(_re.escape(pattern) if o.literal else pattern, 0 if o.case_sensitive else _re.IGNORECASE)
