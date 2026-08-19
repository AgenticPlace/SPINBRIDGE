"""Make `import spinbridge` resolve without installing (pytest sdk/python from the repo root or anywhere)."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
