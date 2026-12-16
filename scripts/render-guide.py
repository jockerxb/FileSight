import sys,re,html,base64
from pathlib import Path
dest=Path(sys.argv[1])
dest.mkdir(exist_ok=True)
def inline(s):
    s=html.escape(s,quote=False)
    s=re.sub(r'\[([^\[\]]+)\]\(([^)]+)\)',lambda m:f'<a href="{link(m[2])}">{m[1]}</a>',s)
    s=re.sub(r'\x60([^\x60]*)\x60',r'<code>\1</code>',s)
    return re.sub(r'\*\*(.*?)\*\*',r'<strong>\1</strong>',s)
def link(t):
    if t.startswith('../'):return 'https://github.com/jockerxb/FileSight/blob/main/'+t[3:]
    return t.replace('.md','.html') if t.startswith('USER_GUIDE.') else t
css="""body{margin:0 auto;max-width:800px;padding:36px 24px 80px;color:#252433;font:16px/1.75 -apple-system,BlinkMacSystemFont,sans-serif;overflow-wrap:anywhere}h1{font-size:30px}h2{font-size:22px;border-top:1px solid #8884;padding-top:20px;margin:32px 0 12px}a{color:#5744c9;text-underline-offset:3px}code{background:#8882;border-radius:5px;padding:2px 6px;font: .93em ui-monospace,monospace}table{border-collapse:collapse;width:100%;text-align:left}th,td{border-bottom:1px solid #8884;padding:7px 10px}th,details{background:#8881}ul,ol{padding-left:24px}li{margin:10px 0}img{max-width:100%;height:auto;display:block;margin:24px auto}details{border-radius:9px;padding:10px 16px}summary{cursor:pointer;color:#6250d7}@media(prefers-color-scheme:dark){body{background:#20242e;color:#e7e7ef}a,summary{color:#c2b8ff}}"""
for lang in ['zh-CN','en']:
    src=Path('docs/USER_GUIDE.'+lang+'.md')
    lines=src.read_text().splitlines()
    out=['<!doctype html><html lang="'+lang+'"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>'+lines[0][2:]+'</title><style>'+css+'</style><body>']
    tag=None
    for line in lines:
        k='table' if line.startswith('|') else 'ul' if line.startswith('- ') else 'ol' if re.match(r'\d+\. ',line) else None
        if k!=tag:
            if tag:out.append(f'</{tag}>')
            if k:out.append(f'<{k}>')
            header=True
            tag=k
        if not line:continue
        if tag=='table':
            if line.startswith('| ---'):continue
            typ='th' if header else 'td'
            out.append('<tr>'+''.join(f'<{typ}>'+inline(cell.strip())+f'</{typ}>' for cell in line[1:-1].split('|'))+'</tr>')
            header=False
        elif tag:out.append('<li>'+inline(line.split(' ',1)[1])+'</li>')
        elif line.startswith('## '):out.append('<h2 id="'+line[3:].lower().replace(' ','-')+'">'+line[3:]+'</h2>')
        elif line.startswith('# '):out.append('<h1>'+line[2:]+'</h1>')
        elif line.startswith(('![','<img')):
            img=re.search(r'images/[-a-z]+\.png',line)[0]
            text=line.split('](')[0][2:] if line.startswith('!') else line.split('alt="')[1].split('"')[0]
            data=base64.b64encode((src.parent/img).read_bytes()).decode()
            out.append('<img alt="'+html.escape(text)+'" src="data:image/png;base64,'+data+'">')
        elif line.startswith('<'):out.append(line)
        else:out.append('<p>'+inline(line)+'</p>')
    doc='\n'.join(out+['</body></html>'])
    assert doc.count('<img ')==2 and doc.count('<table>')==2 and '⌘[' in doc and '⌘⇧C' in doc
    for anchor in re.findall('href="#([^"]+)"',doc):assert f'id="{anchor}"' in doc,anchor
    (dest/(src.stem+'.html')).write_text(doc)
    print(src.name,len(doc),'ok')
