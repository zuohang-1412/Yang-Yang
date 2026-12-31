from contextlib import asynccontextmanager

from fastapi import FastAPI, HTTPException
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from yangyang.children.growth import router as growth_router
from yangyang.family.home_view import router as home_view_router
from yangyang.identity.cards import router as cards_router

from .care.api import router as care_router
from .care.artwork import router as artwork_router
from .care.basic import router as basic_care_router
from .care.enrollment import router as enrollment_router
from .care.pickups import router as pickup_router
from .children.api import router as child_router
from .children.authorizations import router as authorizations_router
from .children.binding import router as binding_router
from .children.child_reviews import router as child_reviews_router
from .children.guardian_reviews import router as reviews_router
from .children.independent import router as independent_router
from .children.joins import router as joins_router
from .children.parents import router as parent_router
from .children.primary import router as primary_router
from .children.profile_checks import router as checks_router
from .children.registration import router as registration_router
from .children.solo import router as solo_router
from .config import Settings
from .family import (
    allowance,  # noqa: F401
    assistance,  # noqa: F401
    backups,  # noqa: F401
    child_works,  # noqa: F401
    excerpts,  # noqa: F401
    face,  # noqa: F401
    focus,  # noqa: F401
    gift_api,  # noqa: F401
    interests,  # noqa: F401
    language,  # noqa: F401
    legacy,  # noqa: F401
    legacy_review,  # noqa: F401
    life,  # noqa: F401
    medicine,  # noqa: F401
    museum,  # noqa: F401
    oral_history,  # noqa: F401
    permissions,  # noqa: F401
    privacy,  # noqa: F401
    reading_plan,  # noqa: F401
    shared_review,  # noqa: F401
    shelf,  # noqa: F401
    story_links,  # noqa: F401
    weekend,  # noqa: F401
)
from .family.admin import router as admin_router
from .family.api import router as family_router
from .family.assign import router as assign_router
from .family.calendar import router as calendar_router
from .family.collaboration import router as collaboration_router
from .family.content import router as content_router
from .family.delegated import router as delegated_router
from .family.elder_web import router as web_router
from .family.elders import router as elder_router
from .family.exchanges import router as exchanges_router
from .family.expenses import router as expense_router
from .family.family_groups import router as family_groups_router
from .family.monthly import router as monthly_router
from .family.photos import router as photos_router
from .family.questions import router as questions_router
from .family.relations import router as relations_router
from .health import router as health_router
from .identity.api import router
from .identity.closure import router as closure_router
from .identity.personal_entries import router as private_entries_router
from .identity.records import router as private_records_router
from .knowledge import router as knowledge_router
from .stories import router as stories_router
from .timeline import router as timeline_router


def create_app(*, engine=None):
    settings = Settings.local()
    db = engine or create_engine(settings.database, hide_parameters=True, pool_pre_ping=True)

    @asynccontextmanager
    async def lifespan(app):
        yield
        if engine is None:
            db.dispose()

    app = FastAPI(title="秧秧开发服务", version="0.5.0", lifespan=lifespan)
    app.state.sessions = sessionmaker(db)
    app.state.key = settings.key
    app.include_router(router)
    app.include_router(cards_router)
    app.include_router(timeline_router)
    app.include_router(knowledge_router)
    app.include_router(closure_router)
    app.include_router(private_records_router)
    app.include_router(private_entries_router)
    app.include_router(binding_router)
    app.include_router(independent_router)
    app.include_router(primary_router)
    app.include_router(family_router)
    app.include_router(assign_router)
    app.include_router(expense_router)
    app.include_router(delegated_router)
    app.include_router(exchanges_router)
    app.include_router(elder_router)
    app.include_router(admin_router)
    app.include_router(content_router)
    app.include_router(photos_router)
    app.include_router(questions_router)
    app.include_router(monthly_router)
    app.include_router(calendar_router)
    app.include_router(relations_router)
    app.include_router(child_router)
    app.include_router(joins_router)
    app.include_router(growth_router)
    app.include_router(authorizations_router)
    app.include_router(child_reviews_router)
    app.include_router(checks_router)
    app.include_router(registration_router)
    app.include_router(parent_router)
    app.include_router(reviews_router)
    app.include_router(solo_router)
    app.include_router(care_router)
    app.include_router(basic_care_router)
    app.include_router(pickup_router)
    app.include_router(enrollment_router)
    app.include_router(artwork_router)
    app.include_router(family_groups_router)
    app.include_router(web_router)
    app.include_router(collaboration_router)
    app.include_router(health_router)
    app.include_router(home_view_router)
    app.include_router(stories_router)

    @app.middleware("http")
    async def no_cache(request, call_next):
        response = await call_next(request)
        response.headers["Cache-Control"] = "no-store"
        return response

    @app.exception_handler(RequestValidationError)
    async def invalid(request, error):
        return JSONResponse({"code": "invalid_input"}, status_code=422)

    @app.exception_handler(HTTPException)
    async def error_response(request, error):
        return JSONResponse({"code": error.detail}, status_code=error.status_code)

    return app
