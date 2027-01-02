import 'package:flutter_test/flutter_test.dart';
import 'package:yomibulle/coeur/synchro.dart';

Lecture l(String c, double d, {int page = 1, bool fini = false, bool retire = false, String serie = 's'}) =>
    Lecture(source: 'local', serie: serie, chapitre: c, page: page, total: 20, date: d, fini: fini, retire: retire);
Entree e(String m, double d, {bool retire = false, List<String> cat = const []}) =>
    Entree(source: 'x', serie: m, titre: m, categories: cat, date: d, retire: retire);

void main() {
  test('la lecture la plus récente gagne, un chapitre fini le reste', () {
    final r = fusionLectures([l('1', 10, page: 20, fini: true), l('1', 20, page: 3)]);
    expect(r.single.page, 3);
    expect(r.single.fini, true);
  });
  test('marqué non lu après la lecture : elle disparaît ; relu ensuite : elle revient', () {
    expect(fusionLectures([l('1', 10), l('1', 20, retire: true)]), isEmpty);
    expect(fusionLectures([l('1', 10), l('1', 20, retire: true), l('1', 30)]).single.date, 30);
  });
  test('un retrait vaut pour toute la série, ou pour tout', () {
    expect(fusionLectures([l('1', 10), l('2', 30), l('*', 20, retire: true)]).single.chapitre, '2');
    expect(fusionLectures([l('1', 10), Lecture(source: '*', serie: '*', chapitre: '*', page: 0, total: 0, date: 20, retire: true)]), isEmpty);
  });
  test('bibliothèque : le changement le plus récent gagne, dans les deux sens', () {
    expect(fusionEntrees([e('a', 10), e('a', 20, retire: true)]).single.retire, true);
    expect(fusionEntrees([e('a', 30, cat: ['Manga']), e('a', 20, retire: true)]).single.categories, ['Manga']);
  });
  test('le fichier écrit se relit comme celui de l’iPad', () {
    final j = l('Tome 01.cbz', 820450876.714409, fini: true).versJson();
    expect(j, {'source': 'local', 'manga': 's', 'chapter': 'Tome 01.cbz', 'page': 1, 'total': 20, 'date': 820450876.714409, 'completed': true});
    expect(l('1', 5, retire: true).versJson()['removed'], true);
    final x = Entree.deJson({'source': 'x', 'manga': 'm', 'title': 'T', 'viewer': 4, 'nsfw': 0, 'categories': ['A'], 'date': 3, 'isRemoved': false});
    expect(x.versJson(), {'source': 'x', 'manga': 'm', 'title': 'T', 'viewer': 4, 'nsfw': 0, 'categories': ['A'], 'date': 3.0, 'isRemoved': false});
  });
  test('un fichier abîmé est ignoré, un élément abîmé aussi', () {
    expect(lireListe('{"records": [', 'records', Lecture.deJson), isEmpty);
    expect(lireListe('{"records": [{"source": 1}, {"source":"a","manga":"b","chapter":"c","page":1,"total":2,"date":4,"completed":false}]}', 'records', Lecture.deJson).length, 1);
  });
  test('les dates comptent depuis 2001, comme sur iOS', () {
    expect(versApple(DateTime.utc(2001)), 0);
    expect(deApple(820450876.5).toUtc().year, 2026);
  });
}
