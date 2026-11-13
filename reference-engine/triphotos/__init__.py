"""Keepers — core engine (pure logic, no UI).

Package layout:
    reader   — schema-introspecting read of a copied Photos.sqlite
    grouping — time-window clustering + confidence scoring
    hashing  — perceptual hashes with original/thumbnail fallback
    keeper   — quality heuristics producing the default keep-set
    plan     — validated deletion plan model
"""

__version__ = "0.1.0"