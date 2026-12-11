package com.miliconfig.vpn

/** HTTP response policy for the explicit Mihomo mixed-port health probes. */
internal object TrafficVerificationPolicy {
    fun downloadSucceeded(statusCode: Int): Boolean =
        statusCode == 204 || statusCode == 200

    fun uploadSucceeded(statusCode: Int): Boolean = statusCode == 200

    fun allSucceeded(downloadStatus: Int, uploadStatus: Int): Boolean =
        downloadSucceeded(downloadStatus) && uploadSucceeded(uploadStatus)
}
