"""Module entrypoint so python3 -m src runs the operations CLI."""
from .cli import main

if __name__ == "__main__":
    raise SystemExit(main())
