import Foundation

public enum CoreClientError: LocalizedError, Sendable {
    case socketNotFound(String)
    case connectionFailed(String)
    case invalidResponse(String)
    case httpError(statusCode: Int, message: String)
    case timeout
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .socketNotFound(let path):
            return "未找到 Mihomo Socket：\(path)\n请检查当前运行模式及内核状态。"
        case .connectionFailed(let msg):
            return "无法连接到代理内核：\(msg)"
        case .invalidResponse(let msg):
            return "内核响应格式异常：\(msg)"
        case .httpError(let code, let msg):
            return "内核返回 HTTP \(code)：\(msg)"
        case .timeout:
            return "请求超时"
        case .cancelled:
            return "请求已取消"
        }
    }
}
