import Darwin
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(EXIT_FAILURE)
}

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    fail("Укажи пути к новой копии и месту установки приложения.")
}

let staged = URL(fileURLWithPath: arguments[1], isDirectory: true)
let installed = URL(fileURLWithPath: arguments[2], isDirectory: true)
guard let identifier = Bundle(url: staged)?.bundleIdentifier else {
    fail("У новой копии отсутствует идентификатор приложения.")
}

var installedInfo = stat()
let renameFlags: UInt32
if lstat(installed.path, &installedInfo) == 0 {
    guard installedInfo.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
          Bundle(url: installed)?.bundleIdentifier == identifier else {
        fail("Путь установки занят другим объектом. \(installed.path)")
    }
    renameFlags = UInt32(RENAME_SWAP)
} else {
    guard errno == ENOENT else {
        perror("Не удалось проверить место установки")
        exit(EXIT_FAILURE)
    }
    renameFlags = UInt32(RENAME_EXCL)
}

guard renamex_np(staged.path, installed.path, renameFlags) == 0 else {
    perror("Не удалось установить Antigravity Proxy")
    exit(EXIT_FAILURE)
}
