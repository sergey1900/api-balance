"""API Balance — agent half.

The plugin's work happens on two other surfaces: a desktop status-bar chip
(``~/.hermes/desktop-plugins/api-balance/plugin.js``) and this package's dashboard backend
(``dashboard/plugin_api.py``, mounted at ``/api/plugins/api-balance/…``). The chip reads the
backend with ``ctx.rest``, so the renderer never sees a credential.

Nothing is added to the agent turn itself — no tools, hooks or slash commands — so ``register``
stays empty. It exists because the loader requires one for a package to load at all, and an
empty registration is what makes this a backend-only plugin.
"""


def register(ctx):
    """No agent-side surface: the backend routes and the desktop chip carry the feature."""
    return None
