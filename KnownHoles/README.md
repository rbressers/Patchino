# The list of known holes

A server makes the list every night and offers it as a file on a website. It needs systemd, `python3`, `curl`, `unzip` and `mail`.

| File | On the server |
|---|---|
| `update.sh`, `known_holes.py` | `known-holes/`, next to the `public_html` folder of the website |
| `patchino-known-holes.service`, `patchino-known-holes.timer` | `/etc/systemd/system/` |

These are copies, so a change here has to be copied to the server too.

The user and the paths in the service are examples, so change them first. Then:

    sudo systemctl daemon-reload
    sudo systemctl enable --now patchino-known-holes.timer
    sudo systemctl start patchino-known-holes    # make the list now
    journalctl -u patchino-known-holes           # see how it went

When it fails, the last list stays and `root` gets an email. The service may use 2 GB of memory, and needs about 1.6 GB.
