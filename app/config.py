import boto3
from botocore.exceptions import ClientError
from pydantic_settings import BaseSettings
from urllib.parse import quote_plus


class Settings(BaseSettings):
    database_url: str = ""
    database_password: str = ""
    aws_region: str = "us-east-1"
    environment: str = "dev"
    log_level: str = "INFO"
    app_version: str = "1.0.0"

    class Config:
        env_file = ".env"


def _get_ssm_parameter(name: str, region: str) -> str:
    """Fetch parameter from AWS SSM Parameter Store."""
    try:
        ssm = boto3.client("ssm", region_name=region)
        response = ssm.get_parameter(Name=name, WithDecryption=True)
        return response["Parameter"]["Value"]
    except ClientError:
        return ""


def _build_database_url(endpoint: str, db_name: str, db_user: str, db_password: str) -> str:
    """Build a PostgreSQL connection URL with credentials."""
    if not endpoint or not db_name or not db_user:
        return ""
    password_part = f":{quote_plus(db_password)}" if db_password else ""
    return f"postgresql://{db_user}{password_part}@{endpoint}/{db_name}?sslmode=require"


def _load_settings() -> Settings:
    base_settings = Settings()
    
    # If DATABASE_URL is not set, try to construct from SSM parameters
    if not base_settings.database_url and base_settings.environment:
        db_endpoint = _get_ssm_parameter(f"/{base_settings.environment}/database-url", base_settings.aws_region)
        db_name = _get_ssm_parameter(f"/{base_settings.environment}/database-name", base_settings.aws_region)
        db_user = _get_ssm_parameter(f"/{base_settings.environment}/database-user", base_settings.aws_region)
        db_password = _get_ssm_parameter(f"/{base_settings.environment}/database-password", base_settings.aws_region)
        
        if db_endpoint and db_name and db_user:
            base_settings.database_url = _build_database_url(
                db_endpoint, db_name, db_user, db_password
            )
    
    return base_settings


settings = _load_settings()
