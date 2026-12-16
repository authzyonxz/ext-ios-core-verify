#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

// Camada de acesso herdada do 3106 (sem jailbreak):
//   kernel     : iOS 17.0–18.7.1 (kexploit_opa334 + sandbox_escape)
//   bad_query  : iOS 26.0–26.6.1
//   worse_query: iOS 26.7–27.2.1 (+27.3.x experimental, exige App Group)
//
// A inicialização é automática no launch (EXAccessAutoStart, chamada por
// main.m), em thread de fundo, sem botão obrigatório. O estado é observável
// pela UI via EXAccessCurrentPhase / EXAccessPhaseDidChangeNotification.

typedef NS_ENUM(NSInteger, EXAccessPhase) {
    EXAccessPhaseIdle = 0,
    EXAccessPhasePreparing,
    EXAccessPhaseActive,
    EXAccessPhaseFailed,
    EXAccessPhaseNeedsAppGroup,
    EXAccessPhaseUnsupported,
};

/// Notificação postada na main thread a cada mudança de fase.
extern NSNotificationName const EXAccessPhaseDidChangeNotification;

const char *EXAccessKind(void);
BOOL EXAccessAvailable(void);
BOOL EXAppGroupMissing(void);

/// Estado atual da inicialização automática.
EXAccessPhase EXAccessCurrentPhase(void);
BOOL EXAccessIsActive(void);
BOOL EXAccessIsPreparing(void);
/// Último erro curto (para diagnóstico/UI); nil quando ativo.
NSString *EXAccessLastError(void);
/// Resumo curto em inglês para logs/diagnóstico.
NSString *EXAccessStatusSummary(void);
/// Backend, iOS, App Group, containers resolvidos, método e último erro.
NSArray<NSString *> *EXAccessDiagnostics(void);

/// Dispara a inicialização automática (idempotente, retorna imediatamente).
/// Deve ser chamada na main thread (usa beginBackgroundTask para continuar em
/// segundo plano). Pode ser chamada mais de uma vez sem reiniciar o exploit.
void EXAccessAutoStart(void);

/// Espera a inicialização automática terminar (bloqueia a thread chamadora,
/// nunca a main thread). Retorna YES se o acesso estiver ativo.
BOOL EXAccessWaitUntilReady(NSTimeInterval timeoutSeconds);

/// Permite nova tentativa após falha. Kernel não é repetido na mesma sessão
/// (é necessário reabrir o app) para não repetir uma cadeia de kernel insegura.
/// Retorna YES se uma nova tentativa foi agendada.
BOOL EXAccessRetry(void);

/// Ativação síncrona de compatibilidade: inicia se necessário, espera e
/// retorna o estado. Não roda o exploit duas vezes.
BOOL EXActivateAccess(void);

/// Sandbox grant de um caminho (handle >= 0 = ok). Kernel escapado retorna 1.
int64_t EXGrantPath(const char *path);
void EXReleaseHandle(int64_t handle);

/// Container de dados do jogo: "ff" -> com.dts.freefireth · "ffmax" ->
/// com.dts.freefiremax. Resolvido no auto-start e cacheado.
NSString *EXContainerPathForGame(const char *gameId);

/// Encerramento gracioso (applicationWillTerminate): libera tokens em cache e
/// impede novas inicializações. Não interrompe uma operação em andamento.
void EXAccessShutdown(void);

#ifdef __cplusplus
}
#endif
