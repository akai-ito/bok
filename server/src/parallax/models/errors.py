"""Safe errors for API, stream and worker boundaries."""

from enum import StrEnum


class ModelError(Exception):
    reason = "provider_error"


class ModelUnavailable(ModelError):
    reason = "unavailable"


class ModelTimeout(ModelError):
    reason = "timeout"


class Reason(StrEnum):
    INVALID_OUTPUT = "invalid_output"
    INVALID_JSON = "invalid_json"


class RejectedResponse(ModelError):
    """An unusable answer. Only these failures are eligible for another attempt."""

    def __init__(
        self,
        reason: StrEnum = Reason.INVALID_OUTPUT,
        *,
        message: str = "The model returned an unusable answer.",
    ):
        # The reason is a metric label. Free-form details belong in the message.
        if not isinstance(reason, StrEnum):
            raise TypeError("Use a named rejection reason.")
        super().__init__(message)
        self.reason = reason
