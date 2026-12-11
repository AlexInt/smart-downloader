import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#endif

// MARK: - AES-128-CBC 解密（无填充，与 iOS/现网行为一致）

public enum SDCrypto {
    /// AES-128-CBC 加密（PKCS7 填充），用于测试构造 C2 加密信封；无 CommonCrypto 平台不支持。
    public static func aesEncryptPadded(_ input: Data, key: Data, iv: Data) throws -> Data {
        guard !key.isEmpty, iv.count == 16 else { throw SDDownloadError.decryptFailed(-1) }
        #if canImport(CommonCrypto)
        let paddedSize = (input.count / 16 + 1) * 16
        var output = Data(count: paddedSize)
        var moved = 0
        var status: CCCryptorStatus = CCCryptorStatus(kCCSuccess)
        output.withUnsafeMutableBytes { outPtr in
            input.withUnsafeBytes { inPtr in
                key.withUnsafeBytes { keyPtr in
                    iv.withUnsafeBytes { ivPtr in
                        status = CCCrypt(
                            CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES128),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress, key.count,
                            ivPtr.baseAddress,
                            inPtr.baseAddress, input.count,
                            outPtr.baseAddress, paddedSize,
                            &moved
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw SDDownloadError.decryptFailed(status) }
        output.count = moved
        return output
        #else
        throw SDDownloadError.decryptFailed(-2)
        #endif
    }

    /// 要求输入长度为 16 的整数倍、密钥非空、IV 16 字节。无填充（CBC 裸解密）。
    public static func aesDecrypt(_ input: Data, key: Data, iv: Data) throws -> Data {
        let blockSize = 16
        guard input.count % blockSize == 0, !key.isEmpty, iv.count == blockSize else {
            throw SDDownloadError.decryptFailed(-1)
        }
        #if canImport(CommonCrypto)
        var output = Data(count: input.count)
        var moved = 0
        var status: CCCryptorStatus = CCCryptorStatus(kCCSuccess)
        let capacity = output.count
        output.withUnsafeMutableBytes { outPtr in
            input.withUnsafeBytes { inPtr in
                key.withUnsafeBytes { keyPtr in
                    iv.withUnsafeBytes { ivPtr in
                        status = CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES128),
                            CCOptions(0),
                            keyPtr.baseAddress, key.count,
                            ivPtr.baseAddress,
                            inPtr.baseAddress, input.count,
                            outPtr.baseAddress, capacity,
                            &moved
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw SDDownloadError.decryptFailed(status) }
        output.count = moved
        return output
        #else
        throw SDDownloadError.decryptFailed(-2)   // 无 CommonCrypto 平台需注入解密器
        #endif
    }
}
