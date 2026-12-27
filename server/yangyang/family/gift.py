"""成长礼只复核当前授权。调用方须在同一事务内按原件汇总全体人物和创作者。"""

from dataclasses import dataclass


@dataclass(frozen=True)
class Source:
    family: str
    digest: str
    author: str
    recorder: str
    occurred: str
    subjects: frozenset[str]
    collaborators: frozenset[str]


@dataclass(frozen=True)
class Consent:
    family: str
    digest: str
    recipient: str
    person: str
    right: str
    revision: int


def review(source: Source, family: str, recipient: str, votes: dict[str, Consent]):
    """返回可比对的授权快照。撤回再授权也必须重新预览。"""
    if family != source.family or not all(
        (family, recipient, source.digest, source.occurred, source.author, source.recorder)
    ):
        raise PermissionError
    required = source.subjects | source.collaborators | {source.author, source.recorder}
    decisions = []
    for person in sorted(required):
        vote = votes.get(person)
        if not person or not vote or vote.revision < 1:
            raise PermissionError
        if vote != Consent(family, source.digest, recipient, person, "transfer", vote.revision):
            raise PermissionError
        decisions.append(vote)
    return source, tuple(decisions)
