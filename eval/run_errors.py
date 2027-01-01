"""Which failed turns say nothing about Heron. Standard library only.

A turn that ends in an error is a failed run, because the person using Heron got no answer. The
exceptions are causes outside Heron and outside the model being measured: a provider's limit, a
login or key that does not work, a service that is down. Those runs are "not measured".
"""

import re

from g7 import is_limit

# The `code` of an `error` event (src/events.rs, error_json).
OUTSIDE_CODES = ("cli_logged_out", "cli_version_untested")

# Sentences from src/llm/explain.rs and src/spending.rs, for causes the owner has to fix or wait out.
# "The model took too long" and "answered with nothing" are not here: those are the model's own failures.
OUTSIDE = re.compile(
    r"API key (?:was not accepted|has expired)|that key (?:was not accepted|has expired)"
    r"|account behind your API key is out of credit|model service is limiting how fast"
    r"|model service does not know the model|model service is having problems of its own"
    r"|could not reach the model|connection to the model dropped|No model is connected yet"
    r"|spending limit", re.I)


def outside_cause(result):
    """True when ``result`` (from ``eve_adapter.turn``) ended for a cause outside Heron and its model."""
    error = result.get("error") or ""
    return result.get("code") in OUTSIDE_CODES or is_limit(error) or bool(OUTSIDE.search(error))
