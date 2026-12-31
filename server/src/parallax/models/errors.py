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
    REPEATED_AUTHOR = "repeated_author"
    REPEATED_PASSAGE = "repeated_passage"
    OVERLONG = "overlong"


class RejectedResponse(ModelError):
    """An unusable answer. Only these failures are eligible for another attempt."""

    def __init__(
        self,
        reason: Reason = Reason.INVALID_OUTPUT,
        *,
        message: str = "The model returned an unusable answer.",
    ):
        super().__init__(message)
        self.reason = reason
