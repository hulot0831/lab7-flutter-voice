"""从四个客户端的固定批次重新计算统一口径的明细和均值。"""
import csv,statistics
from pathlib import Path
root=Path(__file__).resolve().parent
def read(p):
    with p.open(encoding='utf-8-sig') as f:
        return list(csv.DictReader(f))
def build():
    records=[]
    for client in ('flutter','ark','kotlin','swift'):
        group=sorted(read(root/'input'/(client+'.csv')),key=lambda r:r['item_id'])
        assert [r['item_id'] for r in group]==['zh_01','zh_02','zh_03']
        for r in group:
            payload=int(r['bytes'])-(44 if client=='flutter' else 0)
            records.append([client,r['platform'],r['device'],r['item_id'],r['total_ms'],r['rtf'],r['cer'],r['bytes'],payload,r['text']])
        print(client,*(round(statistics.mean(float(x[k]) for x in group),5) for k in ('total_ms','rtf','cer')))
    for i in range(3):
        assert len({(r[8],r[9]) for r in records[i::3]})==1
    with (root/'compare_four.csv').open('w',encoding='utf-8-sig',newline='') as f:
        w=csv.writer(f)
        w.writerow(['client','platform','device','item_id','total_ms','rtf','cer','bytes','pcm_bytes','text'])
        w.writerows(records)
if __name__=='__main__':build()
