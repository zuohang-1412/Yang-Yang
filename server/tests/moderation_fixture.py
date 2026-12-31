from yangyang.identity.models import ModerationRoom


def room_for(number, users):
    author, reader, reviewer, other = users
    members = {
        key: {"account": user["profile"]["yangyangId"], "role": role}
        for key, user, role in [
            ("cm_tree", author, "member"),
            ("cm_sky", reader, "member"),
            ("cm_cloud", reviewer, "reviewer"),
            ("cm_sun", other, "member"),
        ]
    }
    items = {
        "R101": ["cm_tree", "晚风 · 木勺小号，试用赠品，手柄短", "评价"],
        "T102": ["cm_tree", "晚风 · 怎样收纳木勺", "话题"],
        "R103": ["cm_sun", "晨星 · 自购杯垫，易清洗", "评价"],
        "R104": ["cm_tree", "晚风 · 自购茶杯，容量合适", "评价"],
    }
    return ModerationRoom(id=number, roster=members, items=items, events=[])
