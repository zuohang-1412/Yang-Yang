from sqlalchemy import func


def completed_years(birth):
    """统一使用数据库当天的周岁，客户端无需接收生日。"""
    return func.date_part("year", func.age(birth))


def age_mode(years):
    if years is None or years < 0:
        return "unknown"
    if years < 7:
        return "shared"
    if years < 14:
        return "school"
    if years < 18:
        return "teen"
    return "ordinary"
