// Fonctions du moteur BulleFR (Go), compilé en bibliothèque par moteur/ios.sh
#ifndef BULLE_MOTEUR_H
#define BULLE_MOTEUR_H
#ifdef __cplusplus
extern "C" {
#endif
extern char *BulleStart(char *data, char *docs, char *secret);
extern void BulleResume(void);
/// Calcul fait par l'app. Le résultat est alloué avec malloc, et libéré par le moteur.
typedef unsigned char *(*BulleVisionFn)(int kind, const unsigned char *data, long length, long *outLength);
extern void BulleVision(BulleVisionFn f);
#ifdef __cplusplus
}
#endif
#endif
