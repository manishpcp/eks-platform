import logging
import sys
import json
from pythonjsonlogger import jsonlogger


def setup_logging(log_level: str = "INFO"):
    logger = logging.getLogger()
    logger.setLevel(log_level)

    handler = logging.StreamHandler(sys.stdout)
    formatter = jsonlogger.JsonFormatter(
        "%(asctime)s %(name)s %(levelname)s %(message)s %(filename)s %(lineno)d"
    )
    handler.setFormatter(formatter)
    logger.addHandler(handler)

    return logger