//
//  krw_bridge.h
//  RecPlayJailbreak
//
//  C-обёртка над публичным API Terminus (sources/krw/krw.h).
//  Функции возвращают коды KRWStatus из Terminus:
//    KRWStatusOK = 0, KRWStatusNotReady = -1, KRWStatusInvalidArgument = -2,
//    KRWStatusOutOfRange = -3, KRWStatusPrimitiveFailed = -4.
//

#ifndef RPJ_KRW_BRIDGE_H
#define RPJ_KRW_BRIDGE_H

#import <Foundation/Foundation.h>
#import <stdbool.h>
#import <stddef.h>
#import <stdint.h>

NS_ASSUME_NONNULL_BEGIN

/// Код KRWStatusOK (= 0), чтобы Swift не зависел от макросов/импорта NS_ENUM.
FOUNDATION_EXPORT int32_t RPJKrwStatusOKValue(void);

/// Запускает реальную сессию Terminus (KASLR -> скачивание/чтение kernelcache
/// -> вывод layout из точного kernelcache -> ANE -> постоянный socket carrier).
/// БЛОКИРУЮЩАЯ функция: вызывать только на фоновой serial-очереди.
/// На холодном старте может занимать несколько минут и требует интернет,
/// если точный kernelcache ещё не скачан.
FOUNDATION_EXPORT int32_t RPJKrwInit(void (^ _Nullable logger)(NSString *line));

/// Восстанавливает шесть kernel-слов очереди сокета, закрывает сокеты и освобождает
/// ресурсы. ОБЯЗАТЕЛЬНО вызвать перед выходом из процесса или сворачиванием:
/// закрытие сокета carrier до krw_deinit() может вызвать панику ядра (см. krw.h).
FOUNDATION_EXPORT int32_t RPJKrwDeinit(void);

/// Читает size байт по отображённому kernel virtual address. size может быть
/// невыровненным и пересекать страницы ядра.
FOUNDATION_EXPORT int32_t RPJKrwKread(uint64_t address, void *output, size_t size);

/// Пишет size байт по отображённому kernel virtual address.
FOUNDATION_EXPORT int32_t RPJKrwKwrite(uint64_t address, const void *input, size_t size);

/// Быстрая потокобезопасная проверка активности примитива (gContext.primitiveActive).
FOUNDATION_EXPORT bool RPJKrwIsReady(void);

/// Текущий KASLR slide (0, если сессия не активна).
FOUNDATION_EXPORT uint64_t RPJKrwKernelSlide(void);

/// Рантайм-адрес заголовка Mach-O ядра (0, если сессия не активна).
FOUNDATION_EXPORT uint64_t RPJKrwKernelBase(void);

/// Доказательство живого чтения: читает 4 байта по kernelBase через krw_kreadbuf
/// и проверяет MH_MAGIC_64 (0xfeedfacf), как self-test в upstream Terminus.
FOUNDATION_EXPORT bool RPJKrwVerifyKernelMachO(void);

/// Текст последней ошибки Terminus (никогда не nil).
FOUNDATION_EXPORT NSString *RPJKrwLastError(void);

/// Читает строковое значение sysctl (например "hw.machine", "kern.osversion").
FOUNDATION_EXPORT NSString *RPJSystemInfoValue(NSString *sysctlName);

/// Рантайм-адрес PID-hash descriptor, который Terminus вывел из точного
/// kernelcache (unslid адрес + slide). 0, если сессия не активна или
/// descriptor недоступен. Нужен, чтобы найти proc процесса по pid.
FOUNDATION_EXPORT uint64_t RecPlayKernelPIDHashDescriptor(void);

/// Готовит запись в /var/jb из sandbox приложения (iOS 27): выдаёт и потребляет
/// sandbox-токены для /private/var через временное расширение своего tmp-каталога,
/// затем при необходимости создаёт /var/jb (временно разрешая запись в /private/var
/// через APFS fsnode в kernel R/W). Парный вызов RPKEndRootFileWrite() возвращает
/// исходные права и освобождает токены.
/// Прежний вход оставлен deny-by-default: без явного разрешения запись невозможна.
FOUNDATION_EXPORT BOOL RPKBeginRootFileWrite(NSString * _Nullable * _Nullable errorMessage);
/// Разрешение передаётся вызывающим Swift-кодом из текущего DeviceProfile на каждый вызов.
FOUNDATION_EXPORT BOOL RPKBeginRootFileWriteAuthorized(BOOL kernelChangesAllowed,
                                                        NSString * _Nullable * _Nullable errorMessage);
FOUNDATION_EXPORT void RPKEndRootFileWrite(void);
FOUNDATION_EXPORT NSString *RPKRootFileWriteInfo(void);

/// Меняет uid/gid файла или каталога через APFS fsnode (kernel R/W), проверяя
/// совпадение inode/uid/gid/mode с lstat перед записью. Симлинки пропускаются.
FOUNDATION_EXPORT BOOL RPKSetFileOwner(NSString *path, uint32_t uid, uint32_t gid,
                                       NSString * _Nullable * _Nullable errorMessage);
FOUNDATION_EXPORT BOOL RPKSetFileOwnerAuthorized(NSString *path, uint32_t uid, uint32_t gid,
                                                  BOOL kernelChangesAllowed,
                                                  NSString * _Nullable * _Nullable errorMessage);

NS_ASSUME_NONNULL_END

#endif /* RPJ_KRW_BRIDGE_H */
