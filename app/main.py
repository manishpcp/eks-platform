import asyncio
import logging
from contextlib import asynccontextmanager
from datetime import datetime, timezone
from fastapi import FastAPI, Depends, HTTPException, status
from sqlalchemy.orm import Session
from sqlalchemy import text
from app.config import settings
from app.database import get_db, engine, Base
from app.schemas import ItemCreate, ItemUpdate, ItemInDB, HealthResponse, VersionResponse
from app.logging_config import setup_logging
from app import crud

setup_logging(settings.log_level)
logger = logging.getLogger(__name__)


@asynccontextmanager
async def lifespan(app: FastAPI):
    logger.info(f"Starting application in {settings.environment}")
    # Aurora Serverless v2 may be resuming from 0 ACU — retry with backoff
    loop = asyncio.get_event_loop()
    for attempt in range(5):
        try:
            # create_all is blocking — run in thread pool to avoid blocking event loop
            await loop.run_in_executor(None, Base.metadata.create_all, engine)
            logger.info("Database tables ready")
            break
        except Exception as e:
            logger.warning(f"DB not ready (attempt {attempt + 1}/5): {e}")
            if attempt == 4:
                logger.error("Could not connect to database on startup — continuing anyway")
            else:
                await asyncio.sleep(10)
    yield
    logger.info("Shutting down application")


app = FastAPI(
    title="Scalable EKS App",
    version=settings.app_version,
    docs_url="/docs",
    redoc_url="/redoc",
    openapi_url="/openapi.json",
    lifespan=lifespan,
)


@app.get("/health", response_model=HealthResponse)
async def health():
    return HealthResponse(status="healthy", timestamp=datetime.now(timezone.utc))


@app.get("/ready", response_model=HealthResponse)
async def ready(db: Session = Depends(get_db)):
    try:
        db.execute(text("SELECT 1"))
        return HealthResponse(status="ready", timestamp=datetime.now(timezone.utc))
    except Exception as e:
        logger.error(f"Database connection failed: {e}")
        raise HTTPException(status_code=503, detail="Database not ready")


@app.get("/live", response_model=HealthResponse)
async def live():
    return HealthResponse(status="alive", timestamp=datetime.now(timezone.utc))


@app.get("/version", response_model=VersionResponse)
async def version():
    return VersionResponse(version=settings.app_version, environment=settings.environment)


@app.post("/items/", response_model=ItemInDB, status_code=status.HTTP_201_CREATED)
async def create_item(item: ItemCreate, db: Session = Depends(get_db)):
    db_item = crud.create_item(db=db, item=item)
    logger.info(f"Created item {db_item.id}")
    return db_item


@app.get("/items/", response_model=list[ItemInDB])
async def read_items(skip: int = 0, limit: int = 100, db: Session = Depends(get_db)):
    items = crud.get_items(db, skip=skip, limit=limit)
    return items


@app.get("/items/{item_id}", response_model=ItemInDB)
async def read_item(item_id: int, db: Session = Depends(get_db)):
    db_item = crud.get_item(db, item_id=item_id)
    if db_item is None:
        raise HTTPException(status_code=404, detail="Item not found")
    return db_item


@app.put("/items/{item_id}", response_model=ItemInDB)
async def update_item(item_id: int, item: ItemUpdate, db: Session = Depends(get_db)):
    db_item = crud.update_item(db, item_id, item)
    if db_item is None:
        raise HTTPException(status_code=404, detail="Item not found")
    return db_item


@app.delete("/items/{item_id}", response_model=ItemInDB)
async def delete_item(item_id: int, db: Session = Depends(get_db)):
    db_item = crud.delete_item(db, item_id)
    if db_item is None:
        raise HTTPException(status_code=404, detail="Item not found")
    return db_item