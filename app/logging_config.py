import json
import logging
from datetime import datetime, timezone

# Fields attached to a record through `extra=` that should appear in the JSON line.
_EXTRA_FIELDS = ("method", "path", "status_code", "duration_ms")


class JsonFormatter(logging.Formatter):
    def format(self, record: logging.LogRecord) -> str:
        entry = {
            "timestamp": datetime.fromtimestamp(record.created, timezone.utc).isoformat(),
            "level": record.levelname,
            "message": record.getMessage(),
        }
        for field in _EXTRA_FIELDS:
            if hasattr(record, field):
                entry[field] = getattr(record, field)
        if record.exc_info:
            entry["exception"] = self.formatException(record.exc_info)
        return json.dumps(entry)


def configure_logging() -> logging.Logger:
    handler = logging.StreamHandler()
    handler.setFormatter(JsonFormatter())

    logger = logging.getLogger("shipit")
    logger.handlers = [handler]
    logger.setLevel(logging.INFO)
    logger.propagate = False

    # The request middleware logs every request, so silence uvicorn's plain-text access log.
    logging.getLogger("uvicorn.access").disabled = True
    return logger
