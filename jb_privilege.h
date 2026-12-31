//
//  jb_privilege.h
//  RecPlayJailbreak
//
//  Временное повышение прав процесса через kernel R/W (Terminus).
//  Sandbox обычного iOS-приложения не пишет в /var, поэтому для установки
//  Sileo в /var/jb процесс на время операции подменяет свой ucred на ucred
//  launchd (uid 0, без sandbox), а затем возвращает исходный.
//

#ifndef RECPLAY_JB_PRIVILEGE_H
#define RECPLAY_JB_PRIVILEGE_H

#import <Foundation/Foundation.h>
#import <stdint.h>

NS_ASSUME_NONNULL_BEGIN

/// Подменяет p_ucred текущего процесса на ucred launchd (pid 1) через kernel R/W.
/// Возвращает 0 при успехе (getuid() == 0), иначе -1; подробности — в JBPrivilegeLastError().
/// Требует активную сессию Terminus (krw_is_ready()).
FOUNDATION_EXPORT int32_t JBPrivilegeElevate(void);

/// Возвращает исходный ucred процесса и выравнивает refcount launchd-ucred.
/// Возвращает 0 при успехе (или если повышение не выполнялось).
FOUNDATION_EXPORT int32_t JBPrivilegeRestore(void);

/// YES, пока процесс работает с подменённым ucred.
FOUNDATION_EXPORT BOOL JBPrivilegeIsElevated(void);

/// Последняя диагностика/ошибка подмены прав (никогда не nil).
FOUNDATION_EXPORT NSString *JBPrivilegeLastError(void);

NS_ASSUME_NONNULL_END

#endif /* RECPLAY_JB_PRIVILEGE_H */
