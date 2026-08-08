"""Project-local repair for the incomplete Python 3.8 bundled with SoC EDS 20.1.

The vendor installation is missing only ``xml.dom.expatbuilder``.  Load the
matching CPython 3.8.1 standard-library implementation from this directory
without modifying the installed toolchain.
"""

import importlib.util
import os
import sys


def _install_module(module_name, filename):
    if module_name in sys.modules:
        return

    module_path = os.path.join(os.path.dirname(__file__), filename)
    if not os.path.isfile(module_path):
        raise ImportError("missing project-local CPython 3.8.1 " + filename)

    spec = importlib.util.spec_from_file_location(module_name, module_path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    spec.loader.exec_module(module)


_install_module("xml.parsers.expat", "parsers_expat.py")
_install_module("xml.sax.expatreader", "sax_expatreader.py")
_install_module("xml.dom.expatbuilder", "dom_expatbuilder.py")
