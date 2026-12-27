"""从对比 CSV 生成独立 Word 附录，可选从本地实验库导出会议纪要。"""
from pathlib import Path
import sqlite3,sys,json
from docx import Document
from compare import read,root
output=root.parent/'exports'
output.mkdir(exist_ok=True)
d=Document()
for filename in ['compare_honor_asr','compare_iphone_asr','compare_honor_tts','compare_iphone_tts','compare_four']:
    rows=read(root/(filename+'.csv'))
    if len(d.tables): d.add_page_break()
    d.add_heading(filename,1)
    cols=[k for k in ['client','item_id','engine','first_ms','total_ms','rtf','cer','bytes'] if k in rows[0]]
    t=d.add_table(rows=0,cols=len(cols));t.style='Table Grid'
    for row in [dict(zip(cols,cols)),*rows]:
        for c,k in zip(t.add_row().cells,cols):c.text=row[k] or '—'
    d.add_paragraph('时间单位为毫秒，字节数沿用各批次原始统计。缺测值以破折号表示。')
d.save(output/'appendix.docx')
if len(sys.argv)>1:
    db=sqlite3.connect(Path(sys.argv[1]).resolve().as_uri()+'?mode=ro',uri=True)
    d=Document()
    for date,summary,actions in db.execute('select created_at,summary,actions_json from meetings order by id'):
        d.add_heading(date,1);d.add_paragraph(summary)
        for a in json.loads(actions):
            d.add_paragraph(' · '.join(str(a.get(k) or '待确认') for k in ['owner','due','task']))
    db.close()
    d.save(output/'minutes.docx')
