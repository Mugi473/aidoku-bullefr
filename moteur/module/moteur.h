// Fonctions du moteur BulleFR (Go), compilé en bibliothèque par moteur/ios.sh
#ifndef BULLE_MOTEUR_H
#define BULLE_MOTEUR_H
#ifdef __cplusplus
extern "C" {
#endif
extern char *BulleStart(char *data, char *docs, char *secret);
extern void BulleResume(void);
#ifdef __cplusplus
}
#endif
#endif
