import Foundation
import CommonCrypto

/// 知到 8.0.1 appType=1/mode=0 的内置配置。常量来自公开客户端资源，非用户凭据。
/// 登录与课程的签名前缀不同，由请求构造方决定；这里只做 AES-128-CBC/PKCS7。
enum ZhidaoCrypto {
    private static let key = Array("d74b48df1430493c".utf8)
    private static let iv = Array("face0123456789ai".utf8)

    static func encrypt(_ plaintext: String) throws -> String {
        try crypt(Data(plaintext.utf8), operation: CCOperation(kCCEncrypt)).base64EncodedString()
    }

    static func decrypt(_ ciphertext: String) throws -> Data {
        guard let bytes = Data(base64Encoded: ciphertext), !bytes.isEmpty else {
            throw ZhidaoError.invalidResponse
        }
        return try crypt(bytes, operation: CCOperation(kCCDecrypt))
    }

    private static func crypt(_ input: Data, operation: CCOperation) throws -> Data {
        let capacity = input.count + kCCBlockSizeAES128
        var output = [UInt8](repeating: 0, count: capacity)
        var count = 0
        let status = input.withUnsafeBytes { inputBuffer in
            key.withUnsafeBytes { keyBuffer in
                iv.withUnsafeBytes { ivBuffer in
                    output.withUnsafeMutableBytes { outputBuffer in
                        CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                keyBuffer.baseAddress, key.count, ivBuffer.baseAddress,
                                inputBuffer.baseAddress, input.count, outputBuffer.baseAddress, capacity, &count)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw ZhidaoError.invalidResponse }
        return Data(output.prefix(count))
    }
}
