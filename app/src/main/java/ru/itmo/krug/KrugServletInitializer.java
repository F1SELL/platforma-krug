package ru.itmo.krug;

import jakarta.servlet.ServletContext;
import jakarta.servlet.ServletException;
import org.springframework.boot.builder.SpringApplicationBuilder;
import org.springframework.boot.web.servlet.support.SpringBootServletInitializer;

/** Entry point only when the WAR is deployed in an external Servlet container. */
public class KrugServletInitializer extends SpringBootServletInitializer {
    @Override
    protected SpringApplicationBuilder configure(SpringApplicationBuilder builder) {
        return builder.sources(KrugApplication.class).profiles("helios");
    }

    @Override
    public void onStartup(ServletContext context) throws ServletException {
        context.getSessionCookieConfig().setName("KRUGSESSION");
        context.getSessionCookieConfig().setPath(context.getContextPath()+"/");
        super.onStartup(context);
    }
}
