"""Fabrique une fausse sauvegarde Tachimanga, avec le même format d'archive que les vraies. Titres inventés."""
import io, os, sqlite3, sys, tempfile, zipfile

zipfile.ZIP64_LIMIT = 1  # les vraies sauvegardes sont en Zip64, écrites au fil de l'eau


class Fil(io.RawIOBase):
    """Sortie sans retour en arrière : les tailles suivent les données."""
    def __init__(self): self.b = bytearray()
    def writable(self): return True
    def seekable(self): return False
    def write(self, d): self.b += bytes(d); return len(d)
    def flush(self): pass


def archive(files):
    out = Fil()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for name, data in files:
            with z.open(name, "w", force_zip64=True) as f: f.write(data)
    return bytes(out.b)


base = os.path.join(tempfile.mkdtemp(), "t.db")
c = sqlite3.connect(base)
c.executescript("""
CREATE TABLE Source (id BIGINT NOT NULL, "name" VARCHAR(128) NOT NULL, lang VARCHAR(32) NOT NULL);
CREATE TABLE StubSource (id BIGINT PRIMARY KEY, name VARCHAR(128) NOT NULL);
CREATE TABLE Manga (id INTEGER PRIMARY KEY AUTOINCREMENT, url VARCHAR(2048) NOT NULL, title VARCHAR(512) NOT NULL, artist VARCHAR(512) NULL, author VARCHAR(512) NULL,
  description TEXT NULL, genre TEXT NULL, status INT DEFAULT 0 NOT NULL, thumbnail_url VARCHAR(2048) NULL, in_library BOOLEAN DEFAULT 0 NOT NULL, in_library_at BIGINT DEFAULT 0 NOT NULL,
  "source" BIGINT NOT NULL, real_url VARCHAR(2048) NULL);
CREATE TABLE Chapter (id INTEGER PRIMARY KEY AUTOINCREMENT, url VARCHAR(2048) NOT NULL, "name" VARCHAR(512) NOT NULL, date_upload BIGINT DEFAULT 0 NOT NULL, chapter_number SINGLE DEFAULT -1.0 NOT NULL,
  scanlator VARCHAR(128) NULL, "read" BOOLEAN DEFAULT 0 NOT NULL, bookmark BOOLEAN DEFAULT 0 NOT NULL, last_page_read INT DEFAULT 0 NOT NULL, last_read_at BIGINT DEFAULT 0 NOT NULL,
  source_order INT NOT NULL, real_url VARCHAR(2048) NULL, page_count INT DEFAULT -1 NOT NULL, manga INT NOT NULL);
CREATE TABLE Category (id INTEGER PRIMARY KEY AUTOINCREMENT, "name" VARCHAR(64) NOT NULL, "order" INT DEFAULT 0 NOT NULL, "is_delete" BOOLEAN NOT NULL DEFAULT 0);
CREATE TABLE CategoryManga (id INTEGER PRIMARY KEY AUTOINCREMENT, category INT NOT NULL, manga INT NOT NULL);
CREATE TABLE MangaMeta (id INTEGER PRIMARY KEY AUTOINCREMENT, "key" VARCHAR(256) NOT NULL, "value" VARCHAR(4096) NOT NULL, manga_ref INT NOT NULL);
""")
c.execute("INSERT INTO Source VALUES (9001,'Site d''essai','fr')")
c.execute("INSERT INTO StubSource VALUES (9002,'Ancien site')")
c.executemany('INSERT INTO Category VALUES (?,?,?,?)', [(1, 'Manga', 2, 0), (2, 'mag an', 1, 0), (3, 'à', 3, 1)])
for i, (titre, source, cat, etat) in enumerate([("Le Phare de minuit", 9001, 1, 1), ("Chroniques du vent", 9002, 2, 2), ("Sans rangement", 9003, 0, 0), ("Pas en bibliothèque", 9001, 0, 0)], 1):
    c.execute('INSERT INTO Manga VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)', (i, f'/m/{i}', titre, None, 'Autrice', 'Un résumé.', 'Action, Aventure', etat, None, int(i < 4), 1733859750, source, f'https://exemple.test/m/{i}'))
    if cat: c.execute('INSERT INTO CategoryManga(category,manga) VALUES (?,?)', (cat, i))
    for n in range(1, 13):
        lu, page = n <= 5, 6 if n == 6 else 0
        c.execute('INSERT INTO Chapter(url,name,date_upload,chapter_number,scanlator,read,bookmark,last_page_read,last_read_at,source_order,real_url,page_count,manga) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)',
                  (f'/m/{i}/{n}', f'Ch. {n}' if n % 2 else f'Chapitre {n} : La suite', 1795929849341, n, None, lu, n == 3, page, 1798577529 if n in (5, 6) else 0, n, None, 20 if lu else -1, i))
c.execute("INSERT INTO MangaMeta(key,value,manga_ref) VALUES ('flutter_readerMode','webtoon',1)")
c.commit(); c.close()
interieur = archive([("prefs/essai.plist", b"x"), ("tachimanga.db", open(base, "rb").read()), ("pref.json", b"{}")])
open(sys.argv[1], "wb").write(archive([("contents.zip", interieur), ("meta.json", b"{}")]))
