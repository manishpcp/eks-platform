from sqlalchemy.orm import Session
from sqlalchemy.exc import SQLAlchemyError
from app.models import Item
from app.schemas import ItemCreate, ItemUpdate


def get_item(db: Session, item_id: int):
    return db.query(Item).filter(Item.id == item_id).first()


def get_items(db: Session, skip: int = 0, limit: int = 100):
    return db.query(Item).offset(skip).limit(limit).all()


def create_item(db: Session, item: ItemCreate):
    try:
        db_item = Item(name=item.name, description=item.description)
        db.add(db_item)
        db.commit()
        db.refresh(db_item)
        return db_item
    except SQLAlchemyError:
        db.rollback()
        raise


def update_item(db: Session, item_id: int, item: ItemUpdate):
    try:
        db_item = db.query(Item).filter(Item.id == item_id).first()
        if not db_item:
            return None
        if item.name is not None:
            db_item.name = item.name
        if item.description is not None:
            db_item.description = item.description
        db.commit()
        db.refresh(db_item)
        return db_item
    except SQLAlchemyError:
        db.rollback()
        raise


def delete_item(db: Session, item_id: int):
    try:
        db_item = db.query(Item).filter(Item.id == item_id).first()
        if not db_item:
            return None
        db.delete(db_item)
        db.commit()
        return db_item
    except SQLAlchemyError:
        db.rollback()
        raise