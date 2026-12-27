# -*- coding: utf-8 -*-
"""B1 业务记录存储（课件 P74）：SQLite 四张独立表。

表：meetings / translations / lifelogs / bench_runs。

约定：
- 仅使用 Python 标准库；
- decisions/actions/keywords/tags 等 JSON 数组列在读回时解析为 list；
- 模型给出枚举外分类时，lifelogs 写入强制归一到「其他」，tags/actions 非数组归一为 []；
- bench_runs 额外保留实现私有列 payload_json，原样保存提交行，
  供 GET /api/bench/report 导出与 B8 基线一致的 CSV/HTML（P74 公共字段不变）。
"""
from __future__ import annotations

import json
import sqlite3
from datetime import datetime
from pathlib import Path
from typing import Any, Optional, Tuple

CATEGORIES = ['工作', '学习', '健康', '家庭', '财务', '旅行', '其他']
DEFAULT_CATEGORY = '其他'

_SCHEMA = """
CREATE TABLE IF NOT EXISTS meetings (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    title TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL,
    duration_ms INTEGER,
    asr_engine TEXT NOT NULL DEFAULT '',
    transcript TEXT NOT NULL DEFAULT '',
    summary TEXT NOT NULL DEFAULT '',
    decisions_json TEXT NOT NULL DEFAULT '[]',
    actions_json TEXT NOT NULL DEFAULT '[]',
    keywords_json TEXT NOT NULL DEFAULT '[]'
);
CREATE TABLE IF NOT EXISTS translations (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    created_at TEXT NOT NULL,
    source_lang TEXT NOT NULL DEFAULT '',
    target_lang TEXT NOT NULL DEFAULT '',
    source_text TEXT NOT NULL DEFAULT '',
    target_text TEXT NOT NULL DEFAULT '',
    asr_engine TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS lifelogs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    created_at TEXT NOT NULL,
    raw_text TEXT NOT NULL DEFAULT '',
    title TEXT NOT NULL DEFAULT '',
    category TEXT NOT NULL DEFAULT '其他',
    tags_json TEXT NOT NULL DEFAULT '[]',
    mood TEXT NOT NULL DEFAULT '',
    actions_json TEXT NOT NULL DEFAULT '[]',
    asr_engine TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS bench_runs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    created_at TEXT NOT NULL,
    device TEXT NOT NULL DEFAULT '',
    platform TEXT NOT NULL DEFAULT '',
    engine TEXT NOT NULL DEFAULT '',
    kind TEXT NOT NULL DEFAULT '',
    item_id TEXT NOT NULL DEFAULT '',
    ref_text TEXT NOT NULL DEFAULT '',
    text TEXT NOT NULL DEFAULT '',
    first_ms REAL,
    total_ms REAL,
    audio_ms REAL,
    bytes INTEGER,
    cer TEXT NOT NULL DEFAULT '',
    rtf REAL,
    notes TEXT NOT NULL DEFAULT '',
    payload_json TEXT NOT NULL DEFAULT '{}',
    batch_id TEXT NOT NULL DEFAULT '',
    test_mode TEXT NOT NULL DEFAULT '',
    client_key TEXT NOT NULL DEFAULT ''
);
"""

# C2-B：旧库幂等补列（新库已在 _SCHEMA 中含这些列）。
_BENCH_ADDED_COLUMNS = (
    ('batch_id', "TEXT NOT NULL DEFAULT ''"),
    ('test_mode', "TEXT NOT NULL DEFAULT ''"),
    ('client_key', "TEXT NOT NULL DEFAULT ''"),
)


def now_text() -> str:
    return datetime.now().strftime('%Y-%m-%d %H:%M:%S')


def dumps_list(value: Any) -> str:
    if not isinstance(value, list):
        value = []
    return json.dumps(value, ensure_ascii=False)


def loads_list(value: Any) -> list:
    try:
        data = json.loads(value) if isinstance(value, str) else value
    except (TypeError, ValueError):
        return []
    return data if isinstance(data, list) else []


def normalize_category(value: Any) -> str:
    value = str(value or '').strip()
    return value if value in CATEGORIES else DEFAULT_CATEGORY


def as_int(value: Any) -> Optional[int]:
    if value is None or value == '':
        return None
    try:
        result = int(value)
    except (TypeError, ValueError):
        try:
            number = float(value)
        except (TypeError, ValueError):
            return None
        if number != number or number in (float('inf'), float('-inf')):
            return None
        result = int(number)
    return result


def _like_pattern(q: str) -> str:
    escaped = q.replace('\\', '\\\\').replace('%', '\\%').replace('_', '\\_')
    return '%' + escaped + '%'


def _like_clause(columns: Tuple[str, ...], q: str) -> Tuple[str, list]:
    pattern = _like_pattern(q)
    clause = '(' + ' OR '.join(col + " LIKE ? ESCAPE '\\'" for col in columns) + ')'
    return clause, [pattern] * len(columns)


class Store:
    """对单个 SQLite 数据库文件的同步封装；一个 Store 对应一个连接。"""

    def __init__(self, path: Any):
        self.path = Path(path)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.conn: Optional[sqlite3.Connection] = sqlite3.connect(str(self.path))
        self.conn.row_factory = sqlite3.Row
        self.conn.executescript(_SCHEMA)
        self._migrate_bench_columns()
        self.conn.commit()

    def _migrate_bench_columns(self) -> None:
        """C2-B：为 C1/B8 时期创建的 bench_runs 幂等补充批次/模式/幂等键列。"""
        existing = {r['name'] for r in self.conn.execute('PRAGMA table_info(bench_runs)')}
        for name, decl in _BENCH_ADDED_COLUMNS:
            if name not in existing:
                self.conn.execute(f'ALTER TABLE bench_runs ADD COLUMN {name} {decl}')
        # client_key 仅对非空值唯一：空串（B8 旧客户端/旧行）不参与唯一约束。
        self.conn.execute(
            'CREATE UNIQUE INDEX IF NOT EXISTS idx_bench_client_key '
            "ON bench_runs(client_key) WHERE client_key <> ''")

    def close(self) -> None:
        if self.conn is not None:
            self.conn.close()
            self.conn = None

    def __enter__(self) -> 'Store':
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.close()

    # ---------------- meetings ----------------

    def insert_meeting(self, *, title: str = '', created_at: Optional[str] = None,
                       duration_ms: Any = None, asr_engine: str = '', transcript: str = '',
                       summary: str = '', decisions: Any = None, actions: Any = None,
                       keywords: Any = None) -> int:
        cur = self.conn.execute(
            """INSERT INTO meetings
               (title, created_at, duration_ms, asr_engine, transcript, summary,
                decisions_json, actions_json, keywords_json)
               VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)""",
            (str(title or ''), created_at or now_text(), as_int(duration_ms),
             str(asr_engine or ''), str(transcript or ''), str(summary or ''),
             dumps_list(decisions), dumps_list(actions), dumps_list(keywords)))
        self.conn.commit()
        return int(cur.lastrowid)

    @staticmethod
    def _meeting_dict(row: sqlite3.Row) -> dict:
        return {
            'id': row['id'],
            'title': row['title'],
            'created_at': row['created_at'],
            'duration_ms': row['duration_ms'],
            'asr_engine': row['asr_engine'],
            'transcript': row['transcript'],
            'summary': row['summary'],
            'decisions': loads_list(row['decisions_json']),
            'actions': loads_list(row['actions_json']),
            'keywords': loads_list(row['keywords_json']),
        }

    def get_meeting(self, item_id: int) -> Optional[dict]:
        row = self.conn.execute('SELECT * FROM meetings WHERE id=?', (item_id,)).fetchone()
        return self._meeting_dict(row) if row is not None else None

    def list_meetings(self, limit: int = 50, offset: int = 0,
                      q: Optional[str] = None) -> Tuple[list, int]:
        where, params = '', []
        if q:
            clause, qparams = _like_clause(
                ('title', 'transcript', 'summary', 'keywords_json'), q)
            where, params = ' WHERE ' + clause, qparams
        total = self.conn.execute(
            'SELECT COUNT(*) FROM meetings' + where, params).fetchone()[0]
        rows = self.conn.execute(
            'SELECT * FROM meetings' + where + ' ORDER BY id DESC LIMIT ? OFFSET ?',
            params + [int(limit), int(offset)]).fetchall()
        return [self._meeting_dict(r) for r in rows], int(total)

    def delete_meeting(self, item_id: int) -> bool:
        cur = self.conn.execute('DELETE FROM meetings WHERE id=?', (item_id,))
        self.conn.commit()
        return cur.rowcount > 0

    # ---------------- translations ----------------

    def insert_translation(self, *, created_at: Optional[str] = None, source_lang: str = '',
                           target_lang: str = '', source_text: str = '', target_text: str = '',
                           asr_engine: str = '') -> int:
        cur = self.conn.execute(
            """INSERT INTO translations
               (created_at, source_lang, target_lang, source_text, target_text, asr_engine)
               VALUES (?, ?, ?, ?, ?, ?)""",
            (created_at or now_text(), str(source_lang or ''), str(target_lang or ''),
             str(source_text or ''), str(target_text or ''), str(asr_engine or '')))
        self.conn.commit()
        return int(cur.lastrowid)

    @staticmethod
    def _translation_dict(row: sqlite3.Row) -> dict:
        return {
            'id': row['id'],
            'created_at': row['created_at'],
            'source_lang': row['source_lang'],
            'target_lang': row['target_lang'],
            'source_text': row['source_text'],
            'target_text': row['target_text'],
            'asr_engine': row['asr_engine'],
        }

    def get_translation(self, item_id: int) -> Optional[dict]:
        row = self.conn.execute('SELECT * FROM translations WHERE id=?', (item_id,)).fetchone()
        return self._translation_dict(row) if row is not None else None

    def list_translations(self, limit: int = 50, offset: int = 0,
                          q: Optional[str] = None) -> Tuple[list, int]:
        where, params = '', []
        if q:
            clause, qparams = _like_clause(
                ('source_lang', 'target_lang', 'source_text', 'target_text'), q)
            where, params = ' WHERE ' + clause, qparams
        total = self.conn.execute(
            'SELECT COUNT(*) FROM translations' + where, params).fetchone()[0]
        rows = self.conn.execute(
            'SELECT * FROM translations' + where + ' ORDER BY id DESC LIMIT ? OFFSET ?',
            params + [int(limit), int(offset)]).fetchall()
        return [self._translation_dict(r) for r in rows], int(total)

    def delete_translation(self, item_id: int) -> bool:
        cur = self.conn.execute('DELETE FROM translations WHERE id=?', (item_id,))
        self.conn.commit()
        return cur.rowcount > 0

    # ---------------- lifelogs ----------------

    def insert_lifelog(self, *, created_at: Optional[str] = None, raw_text: str = '',
                       title: str = '', category: Any = None, tags: Any = None, mood: str = '',
                       actions: Any = None, asr_engine: str = '') -> int:
        cur = self.conn.execute(
            """INSERT INTO lifelogs
               (created_at, raw_text, title, category, tags_json, mood, actions_json, asr_engine)
               VALUES (?, ?, ?, ?, ?, ?, ?, ?)""",
            (created_at or now_text(), str(raw_text or ''), str(title or ''),
             normalize_category(category), dumps_list(tags), str(mood or ''),
             dumps_list(actions), str(asr_engine or '')))
        self.conn.commit()
        return int(cur.lastrowid)

    @staticmethod
    def _lifelog_dict(row: sqlite3.Row) -> dict:
        return {
            'id': row['id'],
            'created_at': row['created_at'],
            'raw_text': row['raw_text'],
            'title': row['title'],
            'category': row['category'],
            'tags': loads_list(row['tags_json']),
            'mood': row['mood'],
            'actions': loads_list(row['actions_json']),
            'asr_engine': row['asr_engine'],
        }

    def get_lifelog(self, item_id: int) -> Optional[dict]:
        row = self.conn.execute('SELECT * FROM lifelogs WHERE id=?', (item_id,)).fetchone()
        return self._lifelog_dict(row) if row is not None else None

    def list_lifelogs(self, limit: int = 50, offset: int = 0, q: Optional[str] = None,
                      category: Optional[str] = None) -> Tuple[list, int]:
        clauses, params = [], []
        if q:
            clause, qparams = _like_clause(
                ('raw_text', 'title', 'category', 'mood', 'tags_json'), q)
            clauses.append(clause)
            params.extend(qparams)
        if category:
            clauses.append('category = ?')
            params.append(category)
        where = (' WHERE ' + ' AND '.join(clauses)) if clauses else ''
        total = self.conn.execute(
            'SELECT COUNT(*) FROM lifelogs' + where, params).fetchone()[0]
        rows = self.conn.execute(
            'SELECT * FROM lifelogs' + where + ' ORDER BY id DESC LIMIT ? OFFSET ?',
            params + [int(limit), int(offset)]).fetchall()
        return [self._lifelog_dict(r) for r in rows], int(total)

    def lifelog_stats(self) -> dict:
        """七分类计数（含 0）。返回 {"items": [{"category","count"}], "count": total}。"""
        rows = self.conn.execute(
            'SELECT category, COUNT(*) AS n FROM lifelogs GROUP BY category').fetchall()
        counts = {r['category']: int(r['n']) for r in rows}
        items = [{'category': c, 'count': counts.get(c, 0)} for c in CATEGORIES]
        total = int(self.conn.execute('SELECT COUNT(*) FROM lifelogs').fetchone()[0])
        return {'items': items, 'count': total}

    def delete_lifelog(self, item_id: int) -> bool:
        cur = self.conn.execute('DELETE FROM lifelogs WHERE id=?', (item_id,))
        self.conn.commit()
        return cur.rowcount > 0

    # ---------------- bench_runs ----------------

    def insert_bench(self, row: dict, notes: Optional[str] = None,
                     batch_id: str = '', test_mode: str = '',
                     client_key: str = '') -> int:
        # 注意：payload_json 只保存指标协议的规范 row（B1/B8 导出逐格对齐基线 14 列），
        # notes/batch_id/test_mode/client_key 均作为独立列保存，不混入 payload 键集合。
        row = dict(row or {})

        def text(key: str) -> str:
            value = row.get(key, '')
            return '' if value is None else str(value)

        def number(key: str) -> Optional[float]:
            value = row.get(key)
            if value in (None, ''):
                return None
            try:
                return float(value)
            except (TypeError, ValueError):
                return None

        notes_value = text('notes') if notes is None else str(notes)
        payload = json.dumps(row, ensure_ascii=False, default=str)
        cur = self.conn.execute(
            """INSERT INTO bench_runs
               (created_at, device, platform, engine, kind, item_id, ref_text, text,
                first_ms, total_ms, audio_ms, bytes, cer, rtf, notes, payload_json,
                batch_id, test_mode, client_key)
               VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
            (now_text(), text('device'), text('platform'), text('engine'), text('kind'),
             text('item_id'), text('ref_text'), text('text'),
             number('first_ms'), number('total_ms'), number('audio_ms'),
             as_int(row.get('bytes')), row.get('cer', ''), number('rtf'),
             notes_value, payload, str(batch_id or ''), str(test_mode or ''),
             str(client_key or '')))
        self.conn.commit()
        return int(cur.lastrowid)

    @staticmethod
    def _bench_row_dict(sql_row: sqlite3.Row) -> dict:
        """payload 规范字段 + 服务端自增 id/时间 + C2-B 批次/模式/备注列。

        列上的 batch_id/test_mode/notes 是权威值；payload_json 保持 B8 14 键不变。
        """
        try:
            payload = json.loads(sql_row['payload_json'])
        except (TypeError, ValueError):
            payload = {}
        merged = dict(payload) if isinstance(payload, dict) else {}
        merged['id'] = sql_row['id']
        merged['created_at'] = sql_row['created_at']
        merged['notes'] = sql_row['notes'] or ''
        merged['batch_id'] = sql_row['batch_id'] or ''
        merged['test_mode'] = sql_row['test_mode'] or ''
        return merged

    def find_bench_by_client_key(self, client_key: str) -> Optional[dict]:
        """幂等提交：按客户端去重键返回已落库行（含 id），不存在返回 None。"""
        key = str(client_key or '')
        if not key:
            return None
        row = self.conn.execute(
            'SELECT * FROM bench_runs WHERE client_key=? ORDER BY id ASC LIMIT 1',
            (key,)).fetchone()
        return self._bench_row_dict(row) if row is not None else None

    def list_bench_rows(self, filters: Optional[dict] = None) -> list:
        """按 id 升序返回合并后的完整行，支持 batch_id/test_mode/platform/device/engine/kind 精确筛选。"""
        allowed = ('batch_id', 'test_mode', 'platform', 'device', 'engine', 'kind')
        where, params = [], []
        for key in allowed:
            value = (filters or {}).get(key)
            if value is None:
                continue
            value = str(value).strip()
            if not value:
                continue
            where.append(f'{key}=?')
            params.append(value)
        sql = 'SELECT * FROM bench_runs'
        if where:
            sql += ' WHERE ' + ' AND '.join(where)
        sql += ' ORDER BY id ASC'
        rows = self.conn.execute(sql, params).fetchall()
        return [self._bench_row_dict(r) for r in rows]

    def list_bench_payloads(self) -> list:
        """按写入顺序返回完整提交行（payload_json），供报告导出与 B1/B8 回归。"""
        rows = self.conn.execute(
            'SELECT payload_json FROM bench_runs ORDER BY id ASC').fetchall()
        payloads = []
        for r in rows:
            try:
                value = json.loads(r['payload_json'])
            except (TypeError, ValueError):
                continue
            if isinstance(value, dict):
                payloads.append(value)
        return payloads
