#include <catch2/catch_test_macros.hpp>
#include <catch2/generators/catch_generators.hpp>

#include <atomic>
#include <string>
#include <thread>
#include <vector>

#include <boost/asio/io_context.hpp>
#include <boost/asio/ip/tcp.hpp>
#include <boost/beast/core/error.hpp>
#include <boost/beast/core/flat_buffer.hpp>
#include <boost/beast/http/message.hpp>
#include <boost/beast/http/read.hpp>
#include <boost/beast/http/string_body.hpp>
#include <boost/beast/http/write.hpp>
#include <boost/filesystem/fstream.hpp>
#include <boost/filesystem/operations.hpp>
#include <boost/filesystem/path.hpp>

#include "slic3r/Utils/Http.hpp"

using namespace Slic3r;

namespace {

namespace net   = boost::asio;
namespace beast = boost::beast;
namespace http  = beast::http;
using tcp       = net::ip::tcp;

// Answers a POST to /moved with a redirect to /upload, the way a reverse proxy in front of
// Moonraker does, and records the body that reaches /upload.
class RedirectingServer
{
public:
    explicit RedirectingServer(http::status redirect) : m_redirect(redirect)
    {
        m_acceptor.open(tcp::v4());
        m_acceptor.bind({net::ip::make_address("127.0.0.1"), 0});
        m_acceptor.listen();
        m_thread = std::thread([this] { serve(); });
    }

    ~RedirectingServer()
    {
        m_stopping = true;
        tcp::socket wake{m_ioc};
        beast::error_code ec;
        wake.connect(m_acceptor.local_endpoint(), ec);
        m_thread.join();
    }

    std::string url(const std::string& path) const
    {
        return "http://127.0.0.1:" + std::to_string(m_acceptor.local_endpoint().port()) + path;
    }

    // The body that reached /upload, empty if none did.
    std::string uploaded;

private:
    void serve()
    {
        while (!m_stopping) {
            tcp::socket socket{m_ioc};
            beast::error_code ec;
            m_acceptor.accept(socket, ec);
            if (ec || m_stopping)
                return;
            beast::flat_buffer buffer;
            for (;;) {
                http::request<http::string_body> request;
                http::read(socket, buffer, request, ec);
                if (ec)
                    break;
                http::response<http::string_body> response;
                response.version(request.version());
                if (request.target() == "/moved") {
                    response.result(m_redirect);
                    response.set(http::field::location, "/upload");
                } else {
                    uploaded = request.body();
                    response.result(http::status::ok);
                    response.body() = "{\"result\":\"ok\"}";
                }
                response.prepare_payload();
                http::write(socket, response, ec);
                if (ec || !request.keep_alive())
                    break;
            }
        }
    }

    http::status      m_redirect;
    net::io_context   m_ioc;
    tcp::acceptor     m_acceptor{m_ioc};
    std::thread       m_thread;
    std::atomic<bool> m_stopping{false};
};

boost::filesystem::path write_gcode(const std::string& contents)
{
    auto path = boost::filesystem::temp_directory_path() / boost::filesystem::unique_path("orca-http-upload-%%%%-%%%%.gcode");
    boost::filesystem::ofstream(path, std::ios::binary) << contents;
    return path;
}

} // namespace

TEST_CASE("A multipart file upload survives a redirect that resends it", "[Http][Regression]")
{
    // A 307 or 308 makes curl send the POST body again, which it can only do if it can rewind
    // the streamed file part. It could not, and the upload failed with
    // "Send failed since rewinding of the data stream failed" (CURLE_SEND_FAIL_REWIND, error 65).
    const auto redirect = GENERATE(http::status::temporary_redirect, http::status::permanent_redirect);
    RedirectingServer server(redirect);

    std::string gcode = "; G-code\n";
    for (int i = 0; i < 20000; ++i)
        gcode += "G1 X" + std::to_string(i % 200) + " Y10 E0.1\n";
    const auto path = write_gcode(gcode);

    std::string error;
    unsigned    status = 0;
    Http::post(server.url("/moved"))
        .form_add("root", "gcodes")
        .form_add("print", "false")
        .form_add_file("file", path, "part.gcode")
        .on_complete([&](std::string, unsigned http_status) { status = http_status; })
        .on_error([&](std::string, std::string err, unsigned http_status) {
            error  = err;
            status = http_status;
        })
        .perform_sync();
    boost::filesystem::remove(path);

    INFO(error);
    CHECK(error.empty());
    CHECK(status == 200);
    // The whole file, and the text fields before it, arrive after the redirect.
    CHECK(server.uploaded.find("name=\"root\"") != std::string::npos);
    CHECK(server.uploaded.find("filename=\"part.gcode\"") != std::string::npos);
    CHECK(server.uploaded.find(gcode) != std::string::npos);
}

TEST_CASE("A file part with an offset and a length resends the same slice after a redirect", "[Http][Regression]")
{
    // ElegooLink uploads a large file in slices from one path.
    RedirectingServer server(http::status::temporary_redirect);
    const auto        path = write_gcode("0123456789abcdefghij");

    std::string error;
    Http::post(server.url("/moved"))
        .form_add_file("File", path, "slice.gcode", 5, 6)
        .on_error([&](std::string, std::string err, unsigned) { error = err; })
        .perform_sync();
    boost::filesystem::remove(path);

    INFO(error);
    CHECK(error.empty());
    CHECK(server.uploaded.find("\r\n\r\n56789a\r\n") != std::string::npos);
}

TEST_CASE("A PUT upload survives a redirect that resends it", "[Http][Regression]")
{
    RedirectingServer server(http::status::temporary_redirect);
    const std::string contents = "G28\nG1 X10 Y10\n";
    const auto        path     = write_gcode(contents);

    std::string error;
    Http::put(server.url("/moved"))
        .set_put_body(path)
        .on_error([&](std::string, std::string err, unsigned) { error = err; })
        .perform_sync();
    boost::filesystem::remove(path);

    INFO(error);
    CHECK(error.empty());
    CHECK(server.uploaded == contents);
}
