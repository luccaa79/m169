FROM moodlehq/moodle-php-apache:7.4

LABEL maintainer="Luca Vatrella"
LABEL version="1.0."

RUN rm -rf /var/www/html/* /var/www/html/.[!.]* /var/www/html/..?* || true

RUN git clone --depth 1 --branch MOODLE_401_STABLE https://github.com/moodle/moodle.git /var/www/html && \
    rm -rf /var/www/html/.git

COPY config.php /var/www/html/config.php
COPY php.ini /usr/local/etc/php/conf.d/99-moodle.ini

RUN mkdir -p /var/www/moodledata && \
    chown -R www-data:www-data /var/www/html /var/www/moodledata && \
    chmod -R 755 /var/www/html && \
    chmod -R 0777 /var/www/moodledata
